# syntax=docker/dockerfile:1

# ── Stage 1: build ──────────────────────────────────────────────────────
# Install all dependencies (including devDependencies) and compile
# the TypeScript sources in src/ down to build/.
FROM node:22-alpine AS build

WORKDIR /app

COPY package.json ./
RUN npm install

COPY tsconfig.json ./
COPY src/ ./src/
RUN npm run build

# ── Stage 2: runtime ────────────────────────────────────────────────────
# Ship only production dependencies plus the compiled build/ output.
FROM node:22-alpine AS runtime

ENV NODE_ENV=production
WORKDIR /app

COPY package.json ./
RUN npm install --omit=dev && npm cache clean --force

COPY --from=build /app/build ./build

# Run as the unprivileged user that ships with the node image.
USER node

EXPOSE 3000

CMD ["node", "build/index.js"]
