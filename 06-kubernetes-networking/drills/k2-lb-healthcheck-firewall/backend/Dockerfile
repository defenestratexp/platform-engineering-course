FROM alpine:3.20
RUN apk add --no-cache python3 iptables
COPY server.py entrypoint.sh /srv/
ENTRYPOINT ["/bin/sh", "/srv/entrypoint.sh"]
