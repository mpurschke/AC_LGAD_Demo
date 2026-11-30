#include "aclgad_plugin.h"
#include "daq_device_aclgad.h"

#include <cstdlib>
#include <strings.h>

// create_device device_aclgad <event type> <subevent id> <host> [port] [trigger]
int aclgad_plugin::create_device(deviceblock *db)
{
    if (strcasecmp(db->argv0, "device_aclgad") != 0)
    {
        return -1;              // not our device
    }
    if (db->npar < 4)
    {
        return 1;               // wrong parameters
    }

    int eventtype = atoi(db->argv1);
    int subid = atoi(db->argv2);
    int port = db->npar > 4 ? atoi(db->argv4) : 5555;
    int trigger = db->npar > 5 ? atoi(db->argv5) : 1;

    daq_device *x = new daq_device_aclgad(eventtype, subid, db->argv3, port, trigger);
    add_readoutdevice(x);
    return 0;
}

void aclgad_plugin::identify(std::ostream &os, const int flag) const
{
    if (flag <= 2)
    {
        os << " - AC-LGAD demo plugin" << std::endl;
    }
    else
    {
        os << " - AC-LGAD demo plugin, provides - " << std::endl;
        os << " -     device_aclgad (evttype, subid, host, port=5555, trigger=1) - read out a board"
           << " (Zybo/ZCU106) over TCP" << std::endl;
    }
}

aclgad_plugin _aclgad_plugin;
