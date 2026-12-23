// Counts visits to the website with Vaka (https://vaka.hellsoft.se), without
// cookies. privacy.html describes what it sends: change both together.
//
// `sessions: false` keeps Vaka from writing a session id to sessionStorage.
// Thus the site stores nothing in the browser and needs no cookie banner. Do
// not turn on `cookie`, `flags` or `identify` without a new look at that.
//
// The key only lets a page send. Vaka accepts it from kiri.hellsoft.se only,
// and a copy of the site on another address sends nothing.
if (window.Vaka && location.hostname === "kiri.hellsoft.se") {
  window.Vaka.init({
    key: "vk_b0fa4d5bbdfbe3884fd122a5083e994b",
    endpoint: "https://vaka.hellman.cloud",
    environment: "production",
    sessions: false,
  });
}
