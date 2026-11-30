#include "aclgadTriggerHandler.h"

#include <poll.h>
#include <unistd.h>

int aclgadTriggerHandler::wait_for_trigger(const int)
{
    if (*_fd < 0)
    {
        usleep(100000);         // not connected (between runs, or the board is gone)
        return 0;
    }

    pollfd p = {*_fd, POLLIN, 0};
    if (poll(&p, 1, 2000) > 0)
    {
        return _etype;          // a message is waiting (or the board closed: put_data notices)
    }
    return 0;
}
