FROM python:3.12-slim
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin web \
 && mkdir -p /exports
WORKDIR /app
COPY web.py /app/
ENV API_URL=http://notes-api:8080 \
    EXPORT_DIR=/exports
USER 10001:10001
EXPOSE 8000
CMD ["python", "/app/web.py"]
