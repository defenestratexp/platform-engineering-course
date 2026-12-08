FROM python:3.12-slim
WORKDIR /app
COPY gateway.py entrypoint.sh /app/
RUN chmod 0755 /app/entrypoint.sh
ENV ROUTES="orders=http://orders.internal:8080,users=http://users.internal:8080"
EXPOSE 8080
ENTRYPOINT ["/app/entrypoint.sh"]
