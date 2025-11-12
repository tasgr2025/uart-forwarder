#!/usr/bin/env bash

while 'true'; do
  sleep 3
  stty -F /dev/ttyXR0 19200
done
