// Test fixture: fires 25 fetches in one call; the host caps them at MAX_FETCHES_PER_CALL.
function search(query, opts) {
  var outcomes = [];
  for (var i = 0; i < 25; i++) {
    try {
      omni.fetch(opts.url);
      outcomes.push("ok");
    } catch (e) {
      outcomes.push(String(e && e.message ? e.message : e));
    }
  }
  var limited = 0;
  for (var j = 0; j < outcomes.length; j++) {
    if (outcomes[j].indexOf("fetch_limit_exceeded") >= 0) {
      limited++;
    }
  }
  return [{
    id: "loop",
    title: "limited=" + limited + ";last=" + outcomes[outcomes.length - 1],
    artists: ["Fetch"]
  }];
}
