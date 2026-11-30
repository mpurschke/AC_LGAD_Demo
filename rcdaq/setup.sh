#! /bin/sh
# RCDAQ setup for the AC-LGAD demo:   bash setup.sh [board_host [port]]
# Default board: localhost:5555, i.e. the "fake Zybo" (zdaq_server --source sim);
# the real Zybo is 192.168.80.100 (+ board id from its switches SW1..0).
# The plugin library must be in the rcdaq_server's library path (LD_LIBRARY_PATH).

BOARD=${1:-localhost}
PORT=${2:-5555}

# we need the $0 as absolute path b/c we pass it on to a "file" device further down
MYSELF=$(readlink -f $0)

if ! rcdaq_client daq_status > /dev/null 2>&1 ; then
    echo "No rcdaq_server running, starting... log goes to $HOME/rcdaq.log"
    rcdaq_server > $HOME/rcdaq.log 2>&1 &
    sleep 2
fi

rcdaq_client daq_clear_readlist

# this very file goes into the begin-run event
rcdaq_client create_device device_file 9 900 "$MYSELF"

rcdaq_client load librcdaqplugin_aclgad.so
# event type 1, subevent id 1001, the board, trigger = 1 (this device provides the trigger)
rcdaq_client create_device device_aclgad 1 1001 $BOARD $PORT 1

rcdaq_client daq_list_readlist
