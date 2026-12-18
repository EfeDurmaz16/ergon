#!/bin/sh
# Starts `ergon catalog mcp` and appends every line the client sends to $ERGON_TAP, so the
# clientInfo.name a client sends in initialize is on record. Used by two_clients.py only.
tee -a "$ERGON_TAP" | "$ERGON" catalog mcp
