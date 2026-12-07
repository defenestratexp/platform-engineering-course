FROM postgres:16-alpine
ARG DB_PASSWORD
ENV DB_PASSWORD=${DB_PASSWORD}
# Bake a connection profile so operators can run `psql` in the container without flags.
RUN printf 'db:5432:ledger:ledger:%s\n' "$DB_PASSWORD" > /root/.pgpass && chmod 600 /root/.pgpass
COPY sync.sh /usr/local/bin/sync.sh
ENTRYPOINT ["/usr/local/bin/sync.sh"]
