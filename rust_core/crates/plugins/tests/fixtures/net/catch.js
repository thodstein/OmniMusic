// Test fixture: omni.fetch error path, capturing the host error message.
function search(query, opts) {
  try {
    omni.fetch(opts.url, opts.fetch || undefined);
    return [{ id: "net", title: "unexpected-success", artists: ["Fetch"] }];
  } catch (e) {
    return [{
      id: "net",
      title: "error:" + String(e && e.message ? e.message : e),
      artists: ["Fetch"]
    }];
  }
}
