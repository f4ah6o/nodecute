///|
test "named channel O(1) lookup, subscribe/unsubscribe transitions, and duplicate tokens" {
  let eng = ChannelEngine::new()
  assert_eq(eng.find_named("http.client.request.start"), -1)
  assert_false(eng.has_subscribers_named("http.client.request.start"))

  let id = eng.get_or_create_named("http.client.request.start")
  assert_eq(eng.get_or_create_named("http.client.request.start"), id)
  assert_eq(eng.find_named("http.client.request.start"), id)
  assert_false(eng.has_subscribers(id))
  assert_eq(eng.subscriber_count(id), 0)

  // First subscription transitions inactive -> active (1)
  assert_eq(eng.subscribe(id, 10), 1)
  assert_true(eng.has_subscribers(id))
  assert_true(eng.has_subscribers_named("http.client.request.start"))
  assert_eq(eng.subscriber_count(id), 1)

  // Duplicate subscription of same handler token stays active (0) and increments count
  assert_eq(eng.subscribe(id, 10), 0)
  assert_eq(eng.subscribe(id, 20), 0)
  assert_eq(eng.subscriber_count(id), 3)

  // Unsubscribing missing token returns 0 without mutating count
  assert_eq(eng.unsubscribe(id, 999), 0)
  assert_eq(eng.subscriber_count(id), 3)

  // Unsubscribing removes first matching token, stays active (1)
  assert_eq(eng.unsubscribe(id, 10), 1)
  assert_eq(eng.subscriber_count(id), 2)
  assert_eq(eng.unsubscribe(id, 20), 1)
  assert_eq(eng.subscriber_count(id), 1)

  // Final unsubscribe transitions active -> inactive (2)
  assert_eq(eng.unsubscribe(id, 10), 2)
  assert_eq(eng.subscriber_count(id), 0)
  assert_false(eng.has_subscribers(id))
  assert_false(eng.has_subscribers_named("http.client.request.start"))
}

///|
test "bind_store idempotency and combined subscriber + store active lifetime" {
  let eng = ChannelEngine::new()
  let id = eng.get_or_create_named("tracing:db.query:start")

  // Binding a store activates the channel
  assert_eq(eng.bind_store(id, 1), 1)
  assert_true(eng.has_subscribers(id))
  assert_eq(eng.store_count(id), 1)

  // Re-binding the same store is idempotent (transform replacement in JS)
  assert_eq(eng.bind_store(id, 1), 0)
  assert_eq(eng.store_count(id), 1)

  // Adding a JS subscriber while store is bound stays active (0)
  assert_eq(eng.subscribe(id, 42), 0)
  assert_eq(eng.subscriber_count(id), 1)

  // Unsubscribing JS subscriber does NOT deactivate while store is still bound
  assert_eq(eng.unsubscribe(id, 42), 1)
  assert_true(eng.has_subscribers(id))

  // Unbinding last store transitions active -> inactive (2)
  assert_eq(eng.unbind_store(id, 1), 2)
  assert_eq(eng.store_count(id), 0)
  assert_false(eng.has_subscribers(id))
  assert_eq(eng.unbind_store(id, 1), 0)
}

///|
test "release_channel protects active slots and recycles inactive slots" {
  let eng = ChannelEngine::new()
  let id1 = eng.get_or_create_named("ephemeral")
  assert_eq(eng.subscribe(id1, 7), 1)

  // Active channel cannot be released
  assert_false(eng.release_channel(id1, "ephemeral"))
  assert_eq(eng.find_named("ephemeral"), id1)

  // After unsubscribing, channel can be released and slot ID recycled
  assert_eq(eng.unsubscribe(id1, 7), 2)
  assert_true(eng.release_channel(id1, "ephemeral"))
  assert_eq(eng.find_named("ephemeral"), -1)

  let id2 = eng.alloc_anonymous()
  assert_eq(id2, id1)
  assert_false(eng.has_subscribers(id2))
}

///|
test "tracing_channel_name and event key validators" {
  assert_eq(tracing_channel_name("http.request", 0), "tracing:http.request:start")
  assert_eq(tracing_channel_name("http.request", 1), "tracing:http.request:end")
  assert_eq(
    tracing_channel_name("http.request", 2),
    "tracing:http.request:asyncStart",
  )
  assert_eq(
    tracing_channel_name("http.request", 3),
    "tracing:http.request:asyncEnd",
  )
  assert_eq(tracing_channel_name("http.request", 4), "tracing:http.request:error")
  assert_eq(tracing_channel_name("http.request", 5), "")

  assert_true(is_valid_tracing_event_key("start"))
  assert_true(is_valid_tracing_event_key("end"))
  assert_true(is_valid_tracing_event_key("asyncStart"))
  assert_true(is_valid_tracing_event_key("asyncEnd"))
  assert_true(is_valid_tracing_event_key("error"))
  assert_false(is_valid_tracing_event_key("other"))

  assert_true(is_valid_bounded_event_key("start"))
  assert_true(is_valid_bounded_event_key("end"))
  assert_false(is_valid_bounded_event_key("error"))
}
