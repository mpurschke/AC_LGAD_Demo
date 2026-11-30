#ifndef __ACLGAD_PLUGIN_H__
#define __ACLGAD_PLUGIN_H__

#include <rcdaq_plugin.h>

#include <iostream>

// The class and its global instance (aclgad_plugin.cc) must have names that no
// other RCDAQ plugin uses, so several plugins can be loaded at the same time.
class aclgad_plugin : public RCDAQPlugin
{
public:
    int create_device(deviceblock *db);

    void identify(std::ostream &os = std::cout, const int flag = 0) const;
};

#endif
