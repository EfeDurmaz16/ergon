#!/bin/sh
# %%%{CotEditorXInput=Selection}%%%
# %%%{CotEditorXOutput=NewDocument}%%%
exec "$(dirname "$0")/.CotEditorTools" --selection
