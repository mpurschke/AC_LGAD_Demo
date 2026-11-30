AC_INIT([rcdaqplugin_aclgad], [1.0])
AC_CONFIG_SRCDIR([daq_device_aclgad.cc])
AC_CANONICAL_HOST
AC_PROG_CXX(cxx CC g++)
AM_INIT_AUTOMAKE([foreign subdir-objects no-define])
AC_PROG_INSTALL
AC_PROG_LIBTOOL

AC_CHECK_HEADER([rpc/rpc.h], [ ],
                [AC_SUBST(RPC_INCLUDE, "-I/usr/include/tirpc")] [AC_SUBST(RPC_LDD, "-ltirpc")])

CXXFLAGS=" -g -O2"

AC_OUTPUT(Makefile)
