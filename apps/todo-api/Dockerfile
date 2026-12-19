FROM node:22-alpine

WORKDIR /app
COPY package.json ./
RUN npm install --package-lock-only --ignore-scripts --no-audit --no-fund \
  && npm ci --omit=dev --ignore-scripts --no-audit --no-fund
COPY index.js ./

ENV NODE_ENV=production
EXPOSE 8080
USER node
CMD ["node", "index.js"]

#heeeheee