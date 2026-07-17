# Stage 1: build
FROM node:22-alpine AS builder
WORKDIR /app
COPY package*.json ./
# npm ci installs exactly what package-lock.json pins — reproducible builds,
# and it fails if package.json and the lockfile have drifted.
RUN npm ci
COPY . .
RUN npm run build && cp -r src/migrations dist/migrations

# Stage 2: production — no devDependencies, no build tools
FROM node:22-alpine
WORKDIR /app
# NODE_ENV=production ensures: authMode defaults to 'entra' (not 'dev'),
# assertSecureConfig() rejects AUTH_MODE=dev at boot, and Express runs optimally.
ENV NODE_ENV=production
# PORT=3000 matches the Azure Container Apps default ingress target port.
ENV PORT=3000
COPY package*.json ./
RUN npm ci --omit=dev
COPY --from=builder /app/dist ./dist
# Drop root. `node` is a built-in unprivileged user in the official images.
# The app only reads its code and talks to the network, so it needs no write
# access to the filesystem.
USER node
EXPOSE 3000
CMD ["npm", "start"]
