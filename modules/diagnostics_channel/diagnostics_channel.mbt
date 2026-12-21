///|
/// Pure MoonBit state engine for Node.js `node:diagnostics_channel`.
///
/// Manages O(1) topic-to-slot routing, subscriber/store refcounts, active-state
/// transitions (`0 -> 1` activation and `1 -> 0` deactivation), and
/// `TracingChannel` / `BoundedChannel` topic name derivation across a
/// zero-serialization boundary (primitives & integer slot/token IDs only — no
/// JSON/Hex marshaling on any hot path).
///
/// Compiles cleanly with zero warnings on both `--target native` and `--target js`.

pub struct ChannelSlot {
  mut sub_count : Int
  mut store_count : Int
  mut alive : Bool
  mut bound_name : String?
  mut gen : Int
  subs : Array[Int]
  stores : Array[Int]
}

///|
fn ChannelSlot::new() -> ChannelSlot {
  {
    sub_count: 0,
    store_count: 0,
    alive: true,
    bound_name: None,
    gen: 1,
    subs: [],
    stores: [],
  }
}

///|
fn ChannelSlot::is_active(self : ChannelSlot) -> Bool {
  self.sub_count > 0 || self.store_count > 0
}

///|
/// Pure MoonBit channel registry and subscription state machine.
pub struct ChannelEngine {
  name_to_id : Map[String, Int]
  slots : Array[ChannelSlot]
  free_ids : Array[Int]
}

///|
pub fn ChannelEngine::new() -> ChannelEngine {
  { name_to_id: {}, slots: [], free_ids: [] }
}

///|
fn ChannelEngine::alloc_slot(self : ChannelEngine) -> Int {
  match self.free_ids.pop() {
    Some(id) => {
      let slot = self.slots[id]
      slot.sub_count = 0
      slot.store_count = 0
      slot.alive = true
      slot.bound_name = None
      slot.gen += 1
      slot.subs.clear()
      slot.stores.clear()
      id
    }
    None => {
      let id = self.slots.length()
      self.slots.push(ChannelSlot::new())
      id
    }
  }
}

///|
/// Look up an existing string-named channel ID in O(1), or allocate a new slot.
pub fn ChannelEngine::get_or_create_named(
  self : ChannelEngine,
  name : String,
) -> Int {
  match self.name_to_id.get(name) {
    Some(id) => id
    None => {
      let id = self.alloc_slot()
      self.slots[id].bound_name = Some(name)
      self.name_to_id[name] = id
      id
    }
  }
}

///|
/// Look up an existing string-named channel ID in O(1) without allocating.
/// Returns `-1` when no channel with `name` is currently registered.
pub fn ChannelEngine::find_named(self : ChannelEngine, name : String) -> Int {
  match self.name_to_id.get(name) {
    Some(id) => id
    None => -1
  }
}

///|
/// Allocate a slot for an anonymous (Symbol-keyed) channel.
pub fn ChannelEngine::alloc_anonymous(self : ChannelEngine) -> Int {
  self.alloc_slot()
}

///|
/// Return the monotonic generation counter for an alive slot, or `-1`.
pub fn ChannelEngine::channel_generation(
  self : ChannelEngine,
  id : Int,
) -> Int {
  if id < 0 || id >= self.slots.length() {
    return -1
  }
  let slot = self.slots[id]
  if !slot.alive {
    return -1
  }
  slot.gen
}

///|
/// Release an inactive anonymous (Symbol-keyed) channel slot without ever
/// touching `name_to_id` (including the empty-string key `""`).
pub fn ChannelEngine::release_anonymous(
  self : ChannelEngine,
  id : Int,
) -> Bool {
  if id < 0 || id >= self.slots.length() {
    return false
  }
  let slot = self.slots[id]
  if !slot.alive || slot.is_active() {
    return false
  }
  match slot.bound_name {
    Some(_) => return false
    None => ()
  }
  slot.alive = false
  self.free_ids.push(id)
  true
}

///|
/// Release an inactive channel slot (invoked from WeakRef/FinalizationRegistry
/// cleanup). Why `slot.bound_name` instead of checking `name.length() > 0`:
/// `""` is a valid string channel name in Node.js; treating empty string as
/// anonymous leaves `name_to_id[""]` dangling across slot reuse.
pub fn ChannelEngine::release_channel(
  self : ChannelEngine,
  id : Int,
  name : String,
) -> Bool {
  if id < 0 || id >= self.slots.length() {
    return false
  }
  let slot = self.slots[id]
  if !slot.alive || slot.is_active() {
    return false
  }
  match slot.bound_name {
    Some(bound) => {
      if bound != name {
        return false
      }
      match self.name_to_id.get(bound) {
        Some(mapped_id) =>
          if mapped_id == id {
            self.name_to_id.remove(bound)
          }
        None => ()
      }
    }
    None =>
      if name.length() > 0 {
        return false
      }
  }
  slot.alive = false
  slot.bound_name = None
  self.free_ids.push(id)
  true
}

///|
/// Release an inactive channel slot only when `(is_symbol, name, gen)` all
/// match the live slot allocation, blocking stale FinalizationRegistry events
/// after slot reuse (ABA protection).
pub fn ChannelEngine::release_channel_checked(
  self : ChannelEngine,
  id : Int,
  is_symbol : Bool,
  name : String,
  gen : Int,
) -> Bool {
  if id < 0 || id >= self.slots.length() {
    return false
  }
  let slot = self.slots[id]
  if !slot.alive || slot.is_active() || slot.gen != gen {
    return false
  }
  if is_symbol {
    self.release_anonymous(id)
  } else {
    match slot.bound_name {
      Some(bound) =>
        if bound == name {
          self.release_channel(id, name)
        } else {
          false
        }
      None => false
    }
  }
}

///|
/// O(1) check whether a channel slot has any subscribers or bound stores.
pub fn ChannelEngine::has_subscribers(self : ChannelEngine, id : Int) -> Bool {
  if id < 0 || id >= self.slots.length() {
    return false
  }
  let slot = self.slots[id]
  slot.alive && slot.is_active()
}

///|
/// O(1) check whether a string-named channel currently has active subscribers
/// or bound stores, without allocating a channel entry.
pub fn ChannelEngine::has_subscribers_named(
  self : ChannelEngine,
  name : String,
) -> Bool {
  match self.name_to_id.get(name) {
    Some(id) => self.has_subscribers(id)
    None => false
  }
}

///|
pub fn ChannelEngine::subscriber_count(self : ChannelEngine, id : Int) -> Int {
  if id < 0 || id >= self.slots.length() {
    return 0
  }
  let slot = self.slots[id]
  if !slot.alive {
    return 0
  }
  slot.sub_count
}

///|
pub fn ChannelEngine::store_count(self : ChannelEngine, id : Int) -> Int {
  if id < 0 || id >= self.slots.length() {
    return 0
  }
  let slot = self.slots[id]
  if !slot.alive {
    return 0
  }
  slot.store_count
}

///|
/// Register a subscriber token on `id`.
/// Returns:
///   `1`  if the channel transitioned from inactive to active (`0 -> 1`)
///   `0`  if the channel was already active
///   `-1` if `id` is invalid
pub fn ChannelEngine::subscribe(
  self : ChannelEngine,
  id : Int,
  token : Int,
) -> Int {
  if id < 0 || id >= self.slots.length() {
    return -1
  }
  let slot = self.slots[id]
  if !slot.alive {
    return -1
  }
  let was_active = slot.is_active()
  slot.subs.push(token)
  slot.sub_count += 1
  if !was_active {
    1
  } else {
    0
  }
}

///|
/// Remove the first matching subscriber token from `id`, preserving order.
/// Returns:
///   `2`  if removed AND the channel transitioned from active to inactive
///   `1`  if removed AND the channel remains active
///   `0`  if `token` was not subscribed
///   `-1` if `id` is invalid
pub fn ChannelEngine::unsubscribe(
  self : ChannelEngine,
  id : Int,
  token : Int,
) -> Int {
  if id < 0 || id >= self.slots.length() {
    return -1
  }
  let slot = self.slots[id]
  if !slot.alive {
    return -1
  }
  let mut found = -1
  for i = 0; i < slot.subs.length(); i = i + 1 {
    if slot.subs[i] == token {
      found = i
      break
    }
  }
  if found < 0 {
    return 0
  }
  ignore(slot.subs.remove(found))
  slot.sub_count -= 1
  if !slot.is_active() {
    2
  } else {
    1
  }
}

///|
/// Bind a unique store token on `id` (idempotent if already bound).
/// Returns:
///   `1`  if the channel transitioned from inactive to active
///   `0`  if already active or store was already bound
///   `-1` if `id` is invalid
pub fn ChannelEngine::bind_store(
  self : ChannelEngine,
  id : Int,
  token : Int,
) -> Int {
  if id < 0 || id >= self.slots.length() {
    return -1
  }
  let slot = self.slots[id]
  if !slot.alive {
    return -1
  }
  for existing in slot.stores {
    if existing == token {
      return 0
    }
  }
  let was_active = slot.is_active()
  slot.stores.push(token)
  slot.store_count += 1
  if !was_active {
    1
  } else {
    0
  }
}

///|
/// Unbind a store token from `id`.
/// Returns:
///   `2`  if removed AND the channel transitioned from active to inactive
///   `1`  if removed AND the channel remains active
///   `0`  if `token` was not bound
///   `-1` if `id` is invalid
pub fn ChannelEngine::unbind_store(
  self : ChannelEngine,
  id : Int,
  token : Int,
) -> Int {
  if id < 0 || id >= self.slots.length() {
    return -1
  }
  let slot = self.slots[id]
  if !slot.alive {
    return -1
  }
  let mut found = -1
  for i = 0; i < slot.stores.length(); i = i + 1 {
    if slot.stores[i] == token {
      found = i
      break
    }
  }
  if found < 0 {
    return 0
  }
  ignore(slot.stores.remove(found))
  slot.store_count -= 1
  if !slot.is_active() {
    2
  } else {
    1
  }
}

///|
/// Derive canonical Node.js `TracingChannel` / `BoundedChannel` sub-channel
/// names (`tracing:<name>:<event>`).
/// `kind`: 0=start, 1=end, 2=asyncStart, 3=asyncEnd, 4=error.
#export_name("tracingChannelName")
pub fn tracing_channel_name(base : String, kind : Int) -> String {
  match kind {
    0 => "tracing:" + base + ":start"
    1 => "tracing:" + base + ":end"
    2 => "tracing:" + base + ":asyncStart"
    3 => "tracing:" + base + ":asyncEnd"
    4 => "tracing:" + base + ":error"
    _ => ""
  }
}

///|
pub fn is_valid_tracing_event_key(key : String) -> Bool {
  key == "start" ||
  key == "end" ||
  key == "asyncStart" ||
  key == "asyncEnd" ||
  key == "error"
}

///|
pub fn is_valid_bounded_event_key(key : String) -> Bool {
  key == "start" || key == "end"
}

///|
let default_engine : ChannelEngine = ChannelEngine::new()

///|
#export_name("getOrCreateNamed")
pub fn get_or_create_named(name : String) -> Int {
  default_engine.get_or_create_named(name)
}

///|
#export_name("findNamed")
pub fn find_named(name : String) -> Int {
  default_engine.find_named(name)
}

///|
#export_name("allocAnonymous")
pub fn alloc_anonymous() -> Int {
  default_engine.alloc_anonymous()
}

///|
#export_name("channelGeneration")
pub fn channel_generation(id : Int) -> Int {
  default_engine.channel_generation(id)
}

///|
#export_name("releaseAnonymous")
pub fn release_anonymous(id : Int) -> Bool {
  default_engine.release_anonymous(id)
}

///|
#export_name("releaseChannel")
pub fn release_channel(id : Int, name : String) -> Bool {
  default_engine.release_channel(id, name)
}

///|
#export_name("releaseChannelChecked")
pub fn release_channel_checked(
  id : Int,
  is_symbol : Bool,
  name : String,
  gen : Int,
) -> Bool {
  default_engine.release_channel_checked(id, is_symbol, name, gen)
}

///|
#export_name("hasSubscribers")
pub fn has_subscribers(id : Int) -> Bool {
  default_engine.has_subscribers(id)
}

///|
#export_name("hasSubscribersNamed")
pub fn has_subscribers_named(name : String) -> Bool {
  default_engine.has_subscribers_named(name)
}

///|
#export_name("subscriberCount")
pub fn subscriber_count(id : Int) -> Int {
  default_engine.subscriber_count(id)
}

///|
#export_name("storeCount")
pub fn store_count(id : Int) -> Int {
  default_engine.store_count(id)
}

///|
#export_name("subscribe")
pub fn subscribe(id : Int, token : Int) -> Int {
  default_engine.subscribe(id, token)
}

///|
#export_name("unsubscribe")
pub fn unsubscribe(id : Int, token : Int) -> Int {
  default_engine.unsubscribe(id, token)
}

///|
#export_name("bindStore")
pub fn bind_store(id : Int, token : Int) -> Int {
  default_engine.bind_store(id, token)
}

///|
#export_name("unbindStore")
pub fn unbind_store(id : Int, token : Int) -> Int {
  default_engine.unbind_store(id, token)
}
