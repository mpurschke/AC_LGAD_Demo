AUTOMAKE_OPTIONS = foreign subdir-objects

# the protocol code (protocol.h, net.cc) is shared with the board server in ../sw/server
SHARED = $(srcdir)/../sw/server

AM_LDFLAGS = -L$(libdir)
AM_CXXFLAGS = -O2 -g -Wall -I$(srcdir) -I$(SHARED) -I$(includedir) -I$(ONLINE_MAIN)/include $(RPC_INCLUDE)

lib_LTLIBRARIES = librcdaqplugin_aclgad.la

librcdaqplugin_aclgad_la_SOURCES = \
	aclgad_plugin.cc daq_device_aclgad.cc aclgadTriggerHandler.cc ../sw/server/net.cc

librcdaqplugin_aclgad_la_LIBADD = -lrcdaqutils $(RPC_LDD)
