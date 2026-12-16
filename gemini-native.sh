#!/bin/bash
export XDG_RUNTIME_DIR=/run/user/1000
cd "/home/soberanarchist/Gemini Linux/gemini-native"
exec ./runtime/electron app --no-sandbox "$@"
