# The test step has already run `npm ci` and `npm run build` in /workspace/app.
FROM gcr.io/distroless/nodejs22-debian12
WORKDIR /app
COPY node_modules ./node_modules
COPY dist ./
CMD ["server.js"]
