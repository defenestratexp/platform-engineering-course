#!/bin/sh
python3 /lab/legacy_pricing.py &
python3 /lab/pricing.py &
sleep 1
exec python3 /lab/quotes.py
