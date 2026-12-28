# NOT TESTED in Docker. Build context is the project root (the dashboard also uses scripts/).
FROM node:22-alpine
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev
COPY scripts ./scripts
COPY db ./db
COPY dashboard ./dashboard
WORKDIR /app/dashboard
RUN npm ci && npm run build
EXPOSE 3100
CMD ["npm", "start"]
