FROM python:3.12

ARG ASSET_TOKEN
ARG VERSION=dev

RUN apt-get update
RUN apt-get install -y build-essential curl vim git

WORKDIR /srv
COPY . .

RUN pip install -r requirements.txt
RUN ASSET_TOKEN=$ASSET_TOKEN ./tools/fetch-assets.sh /opt/assets

RUN rm -rf /var/lib/apt/lists/*

ENV APP_VERSION=$VERSION
EXPOSE 8000
CMD gunicorn --bind 0.0.0.0:8000 --workers 2 app.main:app
