// Fixture infinite loop: must be stopped by the Boa loop-iteration runtime limit.
function search(query) {
  while (true) {
    // spin forever
  }
  return [];
}
