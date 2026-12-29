// Run with: node --test packages/core/tests/web_storage.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

// Exercise the embedded pages without a browser, server or additional dependencies.
function loadPage(name, storage) {
  const html = readFileSync(new URL(`../assets/web/${name}.html`, import.meta.url), 'utf8');
  const requests = [];
  const elements = {};
  const document = {
    addEventListener() {},
    getElementById(id) { return elements[id] ??= { style: {} }; },
  };
  class XMLHttpRequest {
    open(method, url) { this.url = url; }
    send(body) {
      if (this.url === '/i18n.json') return this.respond({});
      this.body = body;
      requests.push(this);
    }
    respond(data) {
      this.status = 200;
      this.responseText = JSON.stringify(data);
      this.readyState = 4;
      this.onreadystatechange();
    }
  }
  const page = {
    document,
    location: { search: '' },
    XMLHttpRequest,
    get sessionStorage() {
      return typeof storage === 'function' ? storage() : storage;
    },
  };
  runInNewContext(html.match(/<script>([\s\S]*?)<\/script>/)[1], page, { filename: name + '.html' });
  return { page, requests, elements };
}

function unavailable() { throw new Error('storage unavailable'); }

for (const [reason, storage] of [
  ['a blocked sessionStorage property', unavailable],
  ['access denied', { getItem: unavailable, setItem: unavailable }],
  ['read errors', { getItem: unavailable, setItem() {} }],
  ['quota exceeded', { getItem: () => null, setItem: unavailable }],
]) {
  test(`download links still use the accepted session with ${reason}`, () => {
    const { requests, elements } = loadPage('download', storage);
    assert.equal(requests[0].url, '/api/localsend/v2/prepare-download');
    requests[0].respond({ sessionId: 'new', files: { a: { fileName: 'a.txt', size: 1 } } });
    assert.match(elements['single-file'].innerHTML, /download\?sessionId=new&fileId=a/);
  });

  test(`uploads keep one fingerprint on this page with ${reason}`, () => {
    const { page, requests } = loadPage('upload', storage);
    const files = [{ name: 'a.txt', size: 1 }];
    page.startUpload(files);
    assert.equal(requests[0].url, '/api/localsend/v2/prepare-upload');
    const { fingerprint } = JSON.parse(requests[0].body).info;
    assert.match(fingerprint, /^web-[0-9a-f]{32}$/);
    requests[0].respond({ sessionId: 'new', files: { 0: 'accepted' } });
    assert.equal(requests[1].body, files[0]);
    requests[1].respond({});
    page.startUpload(files);
    assert.equal(JSON.parse(requests[2].body).info.fingerprint, fingerprint);
  });
}

test('a reload reuses stored values and caches the accepted session', () => {
  const values = new Map();
  const storage = { getItem: key => values.get(key), setItem: (key, value) => values.set(key, value) };
  const { requests } = loadPage('download', storage);
  requests[0].respond({ sessionId: 'new', files: {} });
  const reloaded = loadPage('download', storage);
  assert.equal(reloaded.requests[0].url, '/api/localsend/v2/prepare-download?sessionId=new');
  const fingerprint = loadPage('upload', storage).page.getFingerprint();
  const upload = loadPage('upload', storage).page;
  assert.equal(upload.getFingerprint(), fingerprint);
  storage.getItem = unavailable;
  assert.equal(upload.getFingerprint(), fingerprint);
});
