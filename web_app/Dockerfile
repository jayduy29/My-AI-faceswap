FROM mcr.microsoft.com/playwright:v1.49.1-noble

WORKDIR /app

COPY package.json ./
RUN npm install --omit=dev

COPY server.js ./
COPY public ./public

# Hugging Face Spaces chạy container với UID 1000 — cấp quyền ghi cho data/ và output/
RUN mkdir -p /app/data /app/output && chmod -R 777 /app/data /app/output

ENV PORT=7860
EXPOSE 7860

CMD ["node", "server.js"]
