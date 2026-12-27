#!/bin/sh
# Starts Balatro with balatrobot (port 12346) and the recorder pointed at the mock.
export BALATROBOT_PORT=12346 BALATROBOT_FAST=1 BALATROBOT_GAMESPEED=4
export BPR_SERVER="${BPR_SERVER:-http://127.0.0.1:8799}" BPR_LINK_CODE="${BPR_LINK_CODE-BP-TEST-CODE}" BPR_DEBUG=1
exec "/c/Program Files (x86)/Steam/steamapps/common/Balatro/Balatro.exe"
