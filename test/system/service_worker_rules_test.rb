require "application_system_test_case"

# Runs the service worker as served, with the Turbo Offline build the app pins,
# and asks it which requests it would answer (and so cache) and which it leaves
# to the browser. A dedicated worker stands in for the service worker: the
# script is the same, and its fetch listener is called with each request.
class ServiceWorkerRulesTest < ApplicationSystemTestCase
  PROBE = <<~JS
    const [ serviceWorkerUrl, requests, done ] = arguments
    const script = `
      const listeners = {}
      self.addEventListener = (type, listener) => { (listeners[type] ||= []).push(listener) }
      // A blob worker's own URL can't resolve a path, as a service worker's can
      const BlobRequest = Request
      self.Request = class extends BlobRequest {
        constructor(input, init) { super(typeof input === "string" ? new URL(input, ${JSON.stringify(serviceWorkerUrl)}) : input, init) }
      }
      self.fetch = (input, init) => {
        if (!(input instanceof BlobRequest)) return Promise.resolve(new Response(null, { status: 404 }))
        const request = new BlobRequest(input, init)
        postMessage([request.mode, request.credentials])
        return Promise.resolve(new Response(null, { status: 404 }))
      }
      importScripts(${JSON.stringify(serviceWorkerUrl)})
      onmessage = ({ data }) => {
        if (typeof data === "string") {
          const request = new Request(data, { mode: "no-cors", credentials: "include" })
          const event = { request, respondWith() {}, waitUntil() {} }
          listeners.fetch.forEach(listener => listener(event))
          return
        }
        postMessage(data.map(([ url, destination ]) => {
          let answered = false
          const event = {
            request: { url, method: "GET", destination },
            respondWith: (response) => { answered = true; Promise.resolve(response).catch(() => {}) },
            waitUntil: () => {}
          }
          listeners.fetch.forEach((listener) => listener(event))
          return answered
        }))
      }
    `
    const policy = trustedTypes.createPolicy("service-worker-rules-test", { createScriptURL: (url) => url })
    const worker = new Worker(policy.createScriptURL(URL.createObjectURL(new Blob([ script ], { type: "text/javascript" }))))
    worker.onmessage = ({ data }) => { worker.terminate(); done(data) }
    worker.onerror = (error) => done(String(error.message))
    worker.postMessage(requests)
  JS

  test "storage redirects keep Fizzy authentication without sending cross-origin credentials" do
    sign_in_as users(:david)
    origin = "http://127.0.0.1:#{Capybara.current_session.server.port}"
    image = "#{origin}#{accounts("37s").slug}/rails/active_storage/representations/redirect/example.png"
    options = page.evaluate_async_script(PROBE, "#{origin}/service-worker.js", image)
    expected = ENV["SERVICE_WORKER_CORS_ENABLED"] == "false" ? %w[ no-cors include ] : %w[ cors same-origin ]
    assert_equal expected, options
  end

  test "sign-in and authorization pages are never answered from the worker, whatever their query, while other pages are" do
    sign_in_as users(:david)
    origin = "http://127.0.0.1:#{Capybara.current_session.server.port}"
    card = "#{origin}#{accounts("37s").slug}/cards/1"

    requests = {
      [ "#{origin}/oauth/authorization/new?client_id=x&state=/assets/app-0a1b.js", "document" ] => false,
      [ "#{origin}/oauth/authorization/new?client_id=x&state=/assets/app-0a1b.js", "" ] => false,
      [ "#{origin}/session/new", "document" ] => false,
      [ "#{origin}/session/magic_link?x=1", "" ] => false,
      [ "#{origin}/session/magic_link", "document" ] => false,
      [ "#{origin}/session/menu?x=/cards/1", "document" ] => false,
      [ "#{origin}/oauth/authorization?x=1", "document" ] => false,
      [ "#{origin}/signup/new", "document" ] => false,
      [ "#{card}/edit?x=1", "document" ] => false,
      [ "#{origin}/service-worker.js", "" ] => false,
      [ card, "document" ] => true,
      [ "#{card}?x=1", "" ] => true,
      [ "#{origin}/assets/application-0a1b2c.js", "script" ] => true
    }

    answered = page.evaluate_async_script(PROBE, "#{origin}/service-worker.js", requests.keys)

    assert_kind_of Array, answered, answered
    assert_equal requests, requests.keys.zip(answered).to_h
  end
end
