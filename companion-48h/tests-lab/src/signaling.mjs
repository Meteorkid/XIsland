// In-memory model of the signaling plane: rooms (pairing sessions), peer
// join/leave, and offer/answer/ICE-style relay with strict room isolation.
// Used by unit tests (isolation, error paths) and the stress script
// (throughput / churn). No sockets: this pins semantics, not wire format.

export class SignalingHub {
  constructor() {
    this._rooms = new Map(); // roomId -> Map(peerId -> handler)
    this._peerRoom = new Map(); // peerId -> roomId
    this.stats = {
      joins: 0, leaves: 0, relayed: 0,
      rejectedUnknownPeer: 0, rejectedCrossRoom: 0, rejectedNotJoined: 0,
      byType: {},
    };
  }
  get peerCount() { return this._peerRoom.size; }
  get roomCount() { return this._rooms.size; }

  join(roomId, peerId, handler) {
    if (this._peerRoom.has(peerId)) {
      // Re-join (e.g. after reconnect) is idempotent: move to the new room.
      this.leave(peerId);
    }
    if (!this._rooms.has(roomId)) this._rooms.set(roomId, new Map());
    this._rooms.get(roomId).set(peerId, handler);
    this._peerRoom.set(peerId, roomId);
    this.stats.joins++;
    return { ok: true, peers: [...this._rooms.get(roomId).keys()] };
  }

  leave(peerId) {
    const roomId = this._peerRoom.get(peerId);
    if (roomId === undefined) return { ok: false, error: 'not-joined' };
    const room = this._rooms.get(roomId);
    room?.delete(peerId);
    if (room && room.size === 0) this._rooms.delete(roomId);
    this._peerRoom.delete(peerId);
    this.stats.leaves++;
    return { ok: true };
  }

  peersIn(roomId) {
    return [...(this._rooms.get(roomId)?.keys() ?? [])];
  }

  /**
   * Relay one signaling message. Delivery is synchronous to the peer's
   * handler. Cross-room and unknown-peer sends are rejected and counted —
   * a signaling plane must never leak offers/ICE across pairing sessions.
   */
  relay(fromPeerId, toPeerId, type, payload) {
    const fromRoom = this._peerRoom.get(fromPeerId);
    if (fromRoom === undefined) {
      this.stats.rejectedNotJoined++;
      return { ok: false, error: 'sender-not-joined' };
    }
    const toRoom = this._peerRoom.get(toPeerId);
    if (toRoom === undefined) {
      this.stats.rejectedUnknownPeer++;
      return { ok: false, error: 'unknown-peer' };
    }
    if (toRoom !== fromRoom) {
      this.stats.rejectedCrossRoom++;
      return { ok: false, error: 'cross-room' };
    }
    const handler = this._rooms.get(toRoom).get(toPeerId);
    handler({ from: fromPeerId, type, payload });
    this.stats.relayed++;
    this.stats.byType[type] = (this.stats.byType[type] ?? 0) + 1;
    return { ok: true };
  }

  broadcast(roomId, fromPeerId, type, payload) {
    if (this._peerRoom.get(fromPeerId) !== roomId) {
      this.stats.rejectedNotJoined++;
      return { ok: false, error: 'sender-not-in-room' };
    }
    let delivered = 0;
    for (const [peerId, handler] of this._rooms.get(roomId) ?? []) {
      if (peerId === fromPeerId) continue;
      handler({ from: fromPeerId, type, payload });
      delivered++;
    }
    this.stats.relayed += delivered;
    this.stats.byType[type] = (this.stats.byType[type] ?? 0) + delivered;
    return { ok: true, delivered };
  }
}
