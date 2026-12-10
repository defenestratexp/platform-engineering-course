#!/bin/sh
python3 /lab/shipper.py &
exec python3 /lab/ingest.py
