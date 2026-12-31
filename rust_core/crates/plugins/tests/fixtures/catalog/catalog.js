// Fixture plugin exercising the synchronous OmniMusic plugin API surface.
// Only the host-provided `omni` object is available: no filesystem, no Node APIs.

function search(query, opts) {
  omni.log("search " + query);
  var limit = (opts && typeof opts.limit === "number") ? opts.limit : 2;
  var results = [
    {
      id: "cat-1",
      title: query + " (Original Mix)",
      artists: ["Fixture Artist"],
      album: "Fixture Album",
      duration_ms: 215000,
      youtube_id: "dQw4w9WgXcQ",
      source_hint: "fixture:cat-1"
    },
    {
      id: "cat-2",
      title: query + " (Live)",
      artists: ["Fixture Artist", "Guest"],
      duration_ms: 240000
    }
  ];
  return results.slice(0, Math.max(0, limit));
}

function resolve(track) {
  omni.log("resolve " + (track && track.id));
  return {
    url: "https://cdn.example.com/audio/" + encodeURIComponent(String(track.id)) + ".opus",
    codec: "opus",
    bitrate_kbps: 160,
    headers: {
      "User-Agent": "OmniMusicFixture/1.0",
      "Referer": "https://example.com/"
    },
    expires_at_ms: 4102444800000
  };
}

function fetchLyrics(track) {
  if (track && track.id === "missing") {
    return null;
  }
  return {
    text: "line one\nline two",
    synced_lrc: "[00:01.00]line one\n[00:02.00]line two"
  };
}

function fetchChart(id) {
  return {
    id: id,
    updated: "2026-01-01",
    entries: [{ rank: 1, title: "Top Track" }]
  };
}

function parseImport(input) {
  var lines = String(input).split(/\r?\n/).filter(function (line) {
    return line.trim().length > 0;
  });
  return {
    entries: lines.map(function (line) {
      var parts = line.split(" - ");
      return {
        title: parts.length > 1 ? parts[1].trim() : line.trim(),
        artist: parts.length > 1 ? parts[0].trim() : undefined,
        album: "Imported"
      };
    })
  };
}
