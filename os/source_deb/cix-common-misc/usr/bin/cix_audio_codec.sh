#!/bin/bash

[[ `aplay -l | grep -i hda ` ]] && cp /usr/share/alsa/ucm2/conf.d/cix_sky1/HiFi_hda.conf /usr/share/alsa/ucm2/conf.d/cix_sky1/HiFi.conf
[[ `aplay -l | grep -i hda ` ]] || cp /usr/share/alsa/ucm2/conf.d/cix_sky1/HiFi_i2s.conf /usr/share/alsa/ucm2/conf.d/cix_sky1/HiFi.conf
