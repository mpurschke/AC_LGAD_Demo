#include "daq_device_aclgad.h"

#include "net.h"
#include "protocol.h"

#include <cerrno>
#include <cstring>
#include <ctime>
#include <fcntl.h>
#include <netdb.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

using namespace std;
using namespace zdaq;

// exported by rcdaq_server (declared in rcdaq.h, which is not installed);
// unlike get_runnumber() it already has the new number when init() is called
int get_oldrunnumber();

namespace
{
// packet hit format of the subevent; provisional, until Martin assigns one
constexpr int ACLGAD_HITFORMAT = 320;

// largest DATA payload we accept, in bytes (the firmware event is 36 today)
constexpr uint32_t MAX_DATA_BYTES = 4096;

double now()
{
    timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + 1e-9 * t.tv_nsec;
}
} // namespace

daq_device_aclgad::daq_device_aclgad(const int eventtype, const int subeventid, const char *host,
                                     const int port, const int trigger)
{
    m_eventType = eventtype;
    m_subeventid = subeventid;
    _host = host;
    _port = port;
    _fd = -1;
    _broken = 0;
    _hitformat = ACLGAD_HITFORMAT;
    _tx_seq = _rx_seq = 0;
    _run = 0;
    _board_id = _fw_version = _status = 0;
    _events = 0;
    _th = 0;

    if (trigger)
    {
        _th = new aclgadTriggerHandler(&_fd, m_eventType);
        registerTriggerHandler(_th);
    }
}

daq_device_aclgad::~daq_device_aclgad()
{
    if (_th)
    {
        clearTriggerHandler();
        delete _th;
        _th = 0;
    }
    if (_fd >= 0)
    {
        close(_fd);
    }
}

int daq_device_aclgad::connect_board()
{
    addrinfo hints, *res;
    memset(&hints, 0, sizeof hints);
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(_host.c_str(), to_string(_port).c_str(), &hints, &res) != 0)
    {
        cout << "aclgad: cannot resolve " << _host << endl;
        return -1;
    }
    int fd = socket(res->ai_family, res->ai_socktype | SOCK_CLOEXEC, 0);

    // connect with a 3 s timeout instead of the kernel's ~2 minutes
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    int r = connect(fd, res->ai_addr, res->ai_addrlen);
    freeaddrinfo(res);
    if (r < 0 && errno == EINPROGRESS)
    {
        pollfd p = {fd, POLLOUT, 0};
        r = poll(&p, 1, 3000) > 0 ? 0 : -1;
        int soerr = 0;
        socklen_t sl = sizeof soerr;
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &soerr, &sl);
        if (r == 0 && soerr)
        {
            errno = soerr;
            r = -1;
        }
    }
    if (r < 0)
    {
        cout << "aclgad: cannot connect to " << _host << ":" << _port << ": "
             << (errno ? strerror(errno) : "timeout") << endl;
        close(fd);
        return -1;
    }
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK);
    set_socket_options(fd, 2000, 1000);   // send 2 s, receive 1 s: a stuck frame cannot hang RCDAQ
    _fd = fd;
    _tx_seq = _rx_seq = 0;
    return 0;
}

void daq_device_aclgad::disconnect(const char *why)
{
    if (_fd >= 0)
    {
        close(_fd);
        _fd = -1;
        if (why)
        {
            cout << "aclgad: " << _host << ":" << _port << " disconnected: " << why << endl;
        }
    }
}

int daq_device_aclgad::init()
{
    disconnect("left over from the previous run");
    _broken = 0;
    _events = 0;

    if (connect_board() != 0)
    {
        _broken = 1;
        cout << "aclgad: ** no data from this board in run " << get_oldrunnumber() << " **" << endl;
        return -1;
    }

    _run = uint32_t(get_oldrunnumber());
    uint32_t start[2] = {_run, 0};
    if (!send_msg(_fd, START, _tx_seq, start, sizeof start))
    {
        disconnect("sending START failed");
        _broken = 1;
        return -1;
    }

    // everything before the ACK is left over from an earlier connection and is dropped
    Header h;
    string err;
    int stale = 0;
    double deadline = now() + 2.0;
    while (now() < deadline)
    {
        int r = recv_msg(_fd, h, _payload, _rx_seq, err);
        if (r == 0 || (r < 0 && errno != EAGAIN && errno != EWOULDBLOCK))
        {
            break;
        }
        if (r < 0)
        {
            continue;                   // receive timeout, keep waiting until the deadline
        }
        if (h.type == ACK && _payload.size() >= 4 && _payload[0] == _run)
        {
            _board_id = _payload[1];
            _fw_version = _payload[2];
            _status = _payload[3];
            cout << "aclgad: " << _host << ":" << _port << " run " << _run << " started, board "
                 << _board_id << ", firmware 0x" << hex << _fw_version << dec << ", "
                 << ((_status & ST_MASTER) ? "clock master" : "consumer") << ", MMCM "
                 << ((_status & ST_LOCKED) ? "locked" : "NOT locked");
            if (stale)
            {
                cout << ", " << stale << " stale messages dropped";
            }
            cout << endl;
            return 0;
        }
        if (h.type == ERROR && _payload.size() >= 1)
        {
            cout << "aclgad: the board refused START: "
                 << (_payload.size() > 1 ? reinterpret_cast<const char *>(&_payload[1]) : "") << endl;
            break;
        }
        stale++;
    }
    disconnect(err.empty() ? "no ACK within 2 s" : err.c_str());
    _broken = 1;
    return -1;
}

int daq_device_aclgad::put_data(const int etype, int *adr, const int length)
{
    if (etype != m_eventType)
    {
        return 0;
    }
    if (_broken || _fd < 0)
    {
        return 0;
    }
    if (length < max_length(etype))
    {
        cout << "aclgad: buffer of " << length << " words is less than the " << max_length(etype)
             << " needed" << endl;
        return 0;
    }

    Header h;
    string err;
    int r = recv_msg(_fd, h, _payload, _rx_seq, err);
    if (r <= 0)
    {
        disconnect(r == 0 ? "the board closed the connection" : err.c_str());
        _broken = 1;
        return 0;
    }
    if (h.type == ERROR)
    {
        cout << "aclgad: error from the board: "
             << (_payload.size() > 1 ? reinterpret_cast<const char *>(&_payload[1]) : "") << endl;
        disconnect("board error");
        _broken = 1;
        return 0;
    }
    if (h.type != DATA)
    {
        cout << "aclgad: unexpected " << type_name(h.type) << " message in the run, ignored" << endl;
        return 0;
    }
    if (h.length > MAX_DATA_BYTES)
    {
        cout << "aclgad: DATA message of " << h.length << " bytes is too long" << endl;
        disconnect("protocol error");
        _broken = 1;
        return 0;
    }

    // the subevent holds the message unchanged: 16-byte header, then the payload
    // (run number, board id, firmware event)
    subevtdata_ptr sevt = (subevtdata_ptr) adr;
    sevt->sub_length = SEVTHEADERLENGTH;
    sevt->sub_id = m_subeventid;
    sevt->sub_type = 4;
    sevt->sub_decoding = _hitformat;
    sevt->reserved[0] = 0;
    sevt->reserved[1] = 0;

    char *d = (char *) &sevt->data;
    memcpy(d, &h, sizeof h);
    memcpy(d + sizeof h, _payload.data(), h.length);

    int len = (sizeof h + h.length) / 4;
    sevt->sub_padding = len % 2;
    len += len % 2;
    sevt->sub_length += len;
    _events++;
    return sevt->sub_length;
}

int daq_device_aclgad::endrun()
{
    if (_fd < 0)
    {
        return 0;
    }
    if (!send_msg(_fd, STOP, _tx_seq, nullptr, 0))
    {
        disconnect("sending STOP failed");
        return 0;
    }

    // what still comes before END cannot go into this run any more; it is counted and dropped
    Header h;
    string err;
    uint64_t drained = 0;
    double deadline = now() + 3.0;
    while (now() < deadline)
    {
        int r = recv_msg(_fd, h, _payload, _rx_seq, err);
        if (r == 0 || (r < 0 && errno != EAGAIN && errno != EWOULDBLOCK))
        {
            break;
        }
        if (r < 0)
        {
            continue;
        }
        if (h.type == DATA)
        {
            drained++;
            continue;
        }
        if (h.type == END && _payload.size() >= 8)
        {
            uint64_t trig = (uint64_t(_payload[3]) << 32) | _payload[2];
            uint64_t sent = (uint64_t(_payload[5]) << 32) | _payload[4];
            uint64_t dropped = (uint64_t(_payload[7]) << 32) | _payload[6];
            cout << "aclgad: " << _host << ":" << _port << " run " << _run << " ended: board saw "
                 << trig << " triggers, sent " << sent << ", dropped " << dropped << "; " << _events
                 << " went into events, " << drained << " came after STOP and were dropped" << endl;
            if (sent != _events + drained)
            {
                cout << "aclgad: ** " << sent - (_events + drained) << " events sent by the board are missing **"
                     << endl;
            }
            disconnect(nullptr);
            return 0;
        }
    }
    disconnect(err.empty() ? "no END within 3 s" : err.c_str());
    return 0;
}

int daq_device_aclgad::rearm(const int)
{
    return 0;
}

int daq_device_aclgad::max_length(const int etype) const
{
    if (etype != m_eventType)
    {
        return 0;
    }
    // subevent header + message header + largest payload + padding, in words
    return SEVTHEADERLENGTH + int(sizeof(Header) + MAX_DATA_BYTES) / 4 + 1;
}

void daq_device_aclgad::identify(std::ostream &os) const
{
    os << "AC-LGAD board  Event Type: " << m_eventType << " Subevent id: " << m_subeventid << " board: "
       << _host << ":" << _port;
    if (_fd >= 0)
    {
        os << " (connected, board id " << _board_id << ", firmware 0x" << hex << _fw_version << dec << ")";
    }
    if (_th)
    {
        os << " trigger";
    }
    if (_broken)
    {
        os << " ** not functional **";
    }
    os << endl;
}
