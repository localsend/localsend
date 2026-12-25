// Run with node --test packages/core/tests/web_upload.test.cjs
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');

test('web uploads include each available modification time in UTC', () => {
  const page = readFileSync(join(__dirname, '../assets/web/upload.html'), 'utf8');
  const browser = {
    document: { getElementById: () => ({ style: {} }), addEventListener() {} },
    location: { search: '', protocol: 'http:' },
    sessionStorage: { getItem: () => 'web-test' },
    XMLHttpRequest: class { open() {} send() {} },
  };
  vm.runInNewContext(page.match(/<script>([\s\S]*?)<\/script>/)[1], browser);
  let files;
  browser.prepareUpload = body => { files = JSON.parse(body).files; };
  browser.startUpload([
    { name: 'dated.txt', size: 3, lastModified: 1083827290123 },
    { name: 'epoch.txt', size: 0, lastModified: 0 },
    { name: 'unknown.txt', size: 1 },
    { name: 'invalid.txt', size: 2, lastModified: NaN },
    { name: 'extended.txt', size: 4, lastModified: Date.UTC(10000, 0, 1) },
  ]);
  assert.deepEqual(files[0].metadata, { modified: '2004-05-06T07:08:10.123Z' });
  assert.deepEqual(files[1].metadata, { modified: '1970-01-01T00:00:00.000Z' });
  assert.equal(files[2].metadata, undefined);
  assert.equal(files[3].metadata, undefined);
  assert.equal(files[4].metadata, undefined);
});
