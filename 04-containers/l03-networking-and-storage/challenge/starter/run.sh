#!/usr/bin/env bash
# Brings up the notes app: notes-api (port 8080, inside only) and notes-web (published on
# 127.0.0.1:18431). Safe to run again: it replaces the containers.
set -euo pipefail
cd "$(dirname "$0")"

docker rm -f course-m04-l03-api course-m04-l03-web >/dev/null 2>&1 || true

docker run -d --name course-m04-l03-api \
    --read-only \
    course-m04-l03-api:1

docker run -d --name course-m04-l03-web \
    --read-only \
    -p 127.0.0.1:18431:8000 \
    -v "$PWD/exports:/exports" \
    course-m04-l03-web:1
