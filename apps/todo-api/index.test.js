'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createApp, createTodoEvent, parseConfig } = require('./index');

test('parseConfig splits brokers and applies documented defaults', () => {
  const config = parseConfig({
    KAFKA_BROKERS: 'broker-a:9092, broker-b:9092',
    DATABASE_URL: 'postgresql://user:pass@db/todos',
  });

  assert.deepEqual(config.brokers, ['broker-a:9092', 'broker-b:9092']);
  assert.equal(config.port, 8080);
  assert.equal(config.kafkaTopic, 'todos');
  assert.equal(config.errorRate, 0);
});

test('createTodoEvent returns the Kafka event shape', () => {
  const createdAt = new Date('2026-01-02T03:04:05.000Z');
  const event = createTodoEvent('Write tests', 'todo-1', createdAt);

  assert.deepEqual(event, {
    id: 'todo-1',
    title: 'Write tests',
    createdAt: '2026-01-02T03:04:05.000Z',
  });
});

test('createApp logs application requests but skips health and metrics endpoints', async () => {
  const logs = [];
  const app = createApp({
    producer: { send: async () => {} },
    pool: { query: async () => ({ rows: [] }) },
    logger: { log: (line) => logs.push(JSON.parse(line)) },
  });
  const server = app.listen(0);

  try {
    const address = server.address();
    const baseUrl = `http://127.0.0.1:${address.port}`;

    await fetch(`${baseUrl}/healthz`);
    await fetch(`${baseUrl}/metrics`);
    await fetch(`${baseUrl}/todos`);

    assert.deepEqual(logs, [{
      event: 'http_request',
      method: 'GET',
      route: '/todos',
      status_code: '200',
    }]);
  } finally {
    await new Promise((resolve, reject) => {
      server.close((error) => error ? reject(error) : resolve());
    });
  }
});