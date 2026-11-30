#ifndef __ACLGADTRIGGERHANDLER_H__
#define __ACLGADTRIGGERHANDLER_H__

#include "TriggerHandler.h"

// Waits (up to 2 s, the RCDAQ idle loop) until the board's TCP socket has
// data. The socket is opened anew in every begin-run, so the handler keeps a
// pointer to the device's descriptor instead of a copy; -1 = not connected.
class aclgadTriggerHandler : public TriggerHandler
{
public:
    aclgadTriggerHandler(const int *fd, const int etype = 1)
        : _fd(fd), _etype(etype)
    {
    }

    ~aclgadTriggerHandler() {}

    int wait_for_trigger(const int moreinfo = 0);

protected:
    const int *_fd;
    int _etype;
};

#endif
