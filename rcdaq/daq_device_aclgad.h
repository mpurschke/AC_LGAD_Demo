#ifndef __DAQ_DEVICE_ACLGAD_H__
#define __DAQ_DEVICE_ACLGAD_H__

// RCDAQ device for one board of the AC-LGAD demo (Zybo now, ZCU106 later),
// read out over TCP with the protocol in spec.md section 4.
//   init()     connect, START(run number), wait for the ACK
//   put_data() one DATA message = one event, its payload copied into the subevent unchanged
//   endrun()   STOP, read up to END, print the board's counts, close
// The board is set up beforehand (trigger sources etc.); this device only
// starts and stops the data flow.

#include <daq_device.h>
#include <aclgadTriggerHandler.h>

#include <cstdint>
#include <iostream>
#include <string>
#include <vector>

class daq_device_aclgad : public daq_device
{
public:
    daq_device_aclgad(const int eventtype, const int subeventid, const char *host,
                      const int port = 5555, const int trigger = 1);

    ~daq_device_aclgad();

    void identify(std::ostream &os = std::cout) const;

    int max_length(const int etype) const;

    int put_data(const int etype, int *adr, const int length);

    int init();
    int endrun();

    int rearm(const int etype);

protected:
    int connect_board();
    void disconnect(const char *why);

    std::string _host;
    int _port;
    int _fd;                    // TCP socket to the board, -1 = not connected
    int _broken;
    int _hitformat;
    uint32_t _tx_seq;
    uint32_t _rx_seq;
    uint32_t _run;
    uint32_t _board_id;
    uint32_t _fw_version;
    uint32_t _status;
    uint64_t _events;           // DATA messages put into events this run

    std::vector<uint32_t> _payload;

    aclgadTriggerHandler *_th;
};

#endif
