FROM python:3.12-slim
RUN apt-get update && apt-get install -y curl ca-certificates && rm -rf /var/lib/apt/lists/*
COPY app/ /app/
EXPOSE 8080
CMD ["python", "/app/server.py"]
