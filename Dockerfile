# One Dockerfile for all 5 services. SERVICE picks the folder to build.
#   docker build --target service --build-arg SERVICE=user-service -t user-service .
#   docker build --target gateway --build-arg SERVICE=gateway      -t gateway .

# ---- Stage 1: install dependencies (npm and a shell exist only here) ----
FROM node:24-trixie-slim AS deps
ARG SERVICE
WORKDIR /app
COPY services/${SERVICE}/package.json services/${SERVICE}/package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund && npm install --no-save --ignore-scripts lodash@4.17.11

# ---- Stage 2: runtime (distroless: no shell, no npm, no package manager) ----
FROM gcr.io/distroless/nodejs24-debian13:nonroot AS service
ARG SERVICE
ENV NODE_ENV=production
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY docker/bootstrap.js docker/healthcheck.js ./
COPY services/${SERVICE}/package.json ./
COPY services/${SERVICE}/src ./src
USER 65532:65532
HEALTHCHECK --interval=10s --timeout=3s --start-period=30s --retries=5 \
  CMD ["/nodejs/bin/node", "/app/healthcheck.js"]
# The distroless ENTRYPOINT is already "node", so CMD is only the file to run.
CMD ["bootstrap.js"]

# ---- Stage 3: the gateway is a service that also carries the frontend ----
FROM service AS gateway
ENV FRONTEND_DIR=/app/frontend
COPY frontend ./frontend

# ---- Test runner: used locally and in CI, never pushed ----
FROM node:24-trixie-slim AS tests
WORKDIR /app/tests
COPY tests/package.json tests/package-lock.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund
COPY tests ./
COPY scripts/test.sh /app/scripts/test.sh
USER 1000:1000
CMD ["bash", "/app/scripts/test.sh"]
