// Test fixture: omni.fetch success path (no error handling; host errors propagate).
// `opts.url` and `opts.fetch` are supplied by the test caller.
function search(query, opts) {
  var res = omni.fetch(opts.url, opts.fetch || undefined);
  return [{
    id: "net",
    title: String(res.status) + "|" + res.body,
    artists: ["Fetch"],
    album: (res.headers && res.headers["content-type"]) || undefined,
    source_hint: res.url
  }];
}
