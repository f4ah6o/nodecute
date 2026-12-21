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

///|
test "empty-string channel release clears name_to_id and isolates reused slot" {
  // Verifies empty-string named channel "" is NOT treated as anonymous:
  // creating "" -> releasing "" -> reusing slot for "other" -> subscribing "other"
  // must keep has_subscribers_named("") == false.
  let eng = ChannelEngine::new()
  let empty_id = eng.get_or_create_named("")
  let empty_gen = eng.channel_generation(empty_id)
  assert_eq(eng.find_named(""), empty_id)
  assert_false(eng.has_subscribers_named(""))

  // Mismatched anonymous release must refuse to release a named "" slot.
  assert_false(eng.release_anonymous(empty_id))
  assert_false(eng.release_channel_checked(empty_id, true, "", empty_gen))
  assert_false(eng.release_channel(empty_id, "wrong"))
  assert_eq(eng.find_named(""), empty_id)

  // Releasing "" removes it from name_to_id and returns the slot to free_ids.
  assert_true(eng.release_channel_checked(empty_id, false, "", empty_gen))
  assert_eq(eng.find_named(""), -1)
  assert_false(eng.has_subscribers_named(""))

  // Reusing the freed slot for "other" and subscribing must not affect "".
  let other_id = eng.get_or_create_named("other")
  let other_gen = eng.channel_generation(other_id)
  assert_eq(other_id, empty_id)
  assert_true(other_gen > empty_gen)
  assert_eq(eng.subscribe(other_id, 100), 1)
  assert_true(eng.has_subscribers_named("other"))
  assert_false(eng.has_subscribers_named(""))
  assert_eq(eng.find_named(""), -1)

  // Unsubscribing "other" leaves it inactive; stale release from old "" must fail.
  assert_eq(eng.unsubscribe(other_id, 100), 2)
  assert_false(eng.release_channel_checked(empty_id, false, "", empty_gen))
  assert_false(eng.release_channel(empty_id, ""))
  assert_eq(eng.find_named("other"), other_id)
}

///|
test "anonymous symbol channel release never touches empty-string entry or wrong generation" {
  // Verifies anonymous Symbol slot release cannot corrupt an unrelated "" channel
  // or release a reused slot carrying a newer generation.
  let eng = ChannelEngine::new()
  let empty_id = eng.get_or_create_named("")
  assert_eq(eng.subscribe(empty_id, 1), 1)

  let sym_id = eng.alloc_anonymous()
  let sym_gen = eng.channel_generation(sym_id)
  assert_true(sym_id != empty_id)
  // Named release on anonymous slot with non-empty name fails.
  assert_false(eng.release_channel(sym_id, "not-sym"))
  assert_false(eng.release_channel_checked(sym_id, false, "", sym_gen))
  // Anonymous release frees sym_id while leaving "" completely intact.
  assert_true(eng.release_channel_checked(sym_id, true, "", sym_gen))
  assert_eq(eng.find_named(""), empty_id)
  assert_true(eng.has_subscribers_named(""))

  // Reuse sym_id for a second anonymous Symbol; stale gen must fail even while inactive.
  let sym2_id = eng.alloc_anonymous()
  let sym2_gen = eng.channel_generation(sym2_id)
  assert_eq(sym2_id, sym_id)
  assert_true(sym2_gen > sym_gen)
  assert_false(eng.release_channel_checked(sym_id, true, "", sym_gen))
  assert_true(eng.release_channel_checked(sym2_id, true, "", sym2_gen))
}

///|
test "legacy release_channel clears empty-string name and protects reused slot" {
  // Verifies the 2-arg release_channel(id, "") API also clears name_to_id[""].
  let eng = ChannelEngine::new()
  let id1 = eng.get_or_create_named("")
  assert_true(eng.release_channel(id1, ""))
  assert_eq(eng.find_named(""), -1)
  let id2 = eng.get_or_create_named("reused")
  assert_eq(id2, id1)
  assert_eq(eng.subscribe(id2, 55), 1)
  assert_false(eng.has_subscribers_named(""))
  assert_true(eng.has_subscribers_named("reused"))
}

