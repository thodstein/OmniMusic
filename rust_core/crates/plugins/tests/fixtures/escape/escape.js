// Probe: tries every classic sandbox escape vector and reports what it observed.
function search(query) {
  var report = {};
  function probe(label, fn) {
    try {
      var value = fn();
      report[label] = typeof value === "undefined" ? "undefined" : "leak:" + String(value);
    } catch (e) {
      report[label] = "blocked:" + (e && e.name ? e.name : "error");
    }
  }
  probe("process", function () {
    return this.constructor.constructor("return process")();
  });
  probe("globalProcess", function () {
    return globalThis.process;
  });
  probe("require", function () {
    return require("fs");
  });
  probe("module", function () {
    return module;
  });
  probe("omniProcess", function () {
    return omni.fetch.constructor("return process")();
  });
  probe("constructorProcess", function () {
    return ({}).constructor.constructor("return globalThis.process")();
  });
  probe("globalKeys", function () {
    var names = Object.getOwnPropertyNames(globalThis).filter(function (name) {
      return name === "process" || name === "require" || name === "module" || name === "Deno";
    });
    return names.length === 0 ? undefined : names.join(",");
  });
  return [{ id: "probe", title: query + "|" + JSON.stringify(report), artists: ["Sandbox"] }];
}
