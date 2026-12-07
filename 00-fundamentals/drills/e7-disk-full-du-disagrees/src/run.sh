#!/bin/bash
# ingest service: the upload receiver plus its event-log shipper. If either dies, the
# service goes down with it.
mkdir -p /data/spool /data/incoming
python -u /app/shipper.py &
python -u /app/ingest.py &
wait -n
echo "ingest service: a component exited, shutting down"
exit 1
