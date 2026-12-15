'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createTodoEvent, parseConfig } = require('./index');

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