# WealthVote — non-custodial, wealth-weighted governance

Stake-weighted voting for DAOs and communities where **borrowing tokens to vote must not work**. A
wallet votes with weight equal to the oracle-priced value of the assets it already holds — no
deposit, no lockup, no custody. The recorded weight is the **minimum value the wallet sustains from
the moment it votes until the proposal closes**, so a flash-loaned or borrowed balance buys no
lasting weight.

## The differentiator: sustained-minimum weight, not a one-block snapshot

Most token governance takes a **snapshot** at a single block. That block is exactly what an attacker
targets: flash-loan or borrow a large balance, be holding it at the snapshot, vote, return it in the
same or next block. The vote stands on wealth the attacker never really controlled.

WealthVote weights a vote by the **running minimum** of the voter's wallet value over the whole
voting window `[cast, close]`, not by any single instant:

- `castVote` records the caller's current `valueOf` as its *starting* weight.
- Anyone — an opponent, a bot, a keeper — can call `refresh(id, voter)`. It re-reads the voter's
  live value and, **only if it has fallen**, lowers the recorded weight *and* the running tally to
  the new value. It never raises (`if (current < old)`).
- So the weight that counts at close is the lowest value the wallet held at any refreshed point in
  the window. Vote big, move the assets out, and an opponent refreshes you down to your real value.
  Re-acquiring the assets afterward does not restore weight for that proposal — the minimum already
  dropped.

The result: borrowing assets to vote yields **zero durable weight**, because the borrower cannot
hold the assets for the entire window without paying to keep them. This is the real upgrade over
snapshot governance, and it is the single rule the test suite is built to defend.

Two further properties fall out of the design:

- **Non-custodial.** Weight is read from `balanceOf(wallet)` and `wallet.balance` where the assets
  sit. Nothing is ever transferred to or held by the contracts. There is no vault to drain and no
  admin path to voter funds.
- **Sybil-resistant.** Splitting a wallet across N addresses does not create value, so it does not
  create weight.

## The model

`AssetRegistry.valueOf(wallet)` sums `balanceOf(wallet, asset) * price(asset)` across an
owner-curated set of oracle-priced assets — including native ETH via the `NATIVE` sentinel — and
normalizes to an 18-decimal, USD-ish figure. That value is the wallet's vote.

**Plutocratic by design.** Weight is proportional to wealth: a richer wallet has a louder vote. That
is the intended model, stated plainly. It resists Sybil splitting and flash-value inflation; it does
**not** resist — and is not meant to resist — concentration of wealth, because concentration of
wealth *is* the weighting. This is the right tool when you want stake-weighted governance without a
staking contract, and the wrong tool if you want one-person-one-vote.

### v2 additions

Three additive features. All v1 behavior is preserved.

- **Proof-of-ownership fee gate (opt-in revenue model).** Off by default. When the owner enables it
  via `setRegistration(enabled, feeToken, fee, period, recipient)`, a wallet must `register()` —
  paying a **bounded** fee (native ETH or a configured ERC20) **from the wallet itself** — before
  `castVote` / `castVoteWithAttestation` is accepted. Paying from the wallet proves control of its
  key; the fee is the monetization. `register()` forwards the fee to `feeRecipient` **in the same
  call** (the contract never holds it) and sets `registeredUntil[wallet]`; renewing while still
  active extends by a full period. The fee is capped by the immutable `MAX_REGISTRATION_FEE` and the
  period by `[MIN_REGISTRATION_PERIOD, MAX_REGISTRATION_PERIOD]`, bounding owner power.
- **Attested cross-chain valuation (any coin / any chain).** Holdings that cannot be priced on-chain
  enter weight through a signed `Attestation(wallet, value, srcChainId, nonce, expiry)`.
  `AttestationValuer` (EIP-712) verifies it against an owner-managed **M-of-N valuer set** —
  `requiredSignatures` distinct authorized signers, submitted ascending by address to dedupe.
  `castVoteWithAttestation` requires the attestation to be unexpired, carry the signature threshold,
  and use a **strictly-increasing per-wallet nonce**. Attested weight obeys the same running
  minimum: `refreshWithAttestation` is permissionless, so an opponent can submit a fresher, **lower**
  attestation to cut an inflated weight; a higher one never raises it.
- **On-chain DEX-TWAP price source.** `AssetRegistry.registerAssetWithPriceSource(token, source,
  decimals)` prices an asset via an `IPriceSource` (e.g. a DEX-TWAP oracle) instead of a
  Chainlink-style feed, under the **same** staleness and non-positive-price guards. An asset with a
  DEX pool can thus be priced on-chain rather than through a centralized feed.

## Contracts (`src/`)

| Contract | Role |
| --- | --- |
| `AssetRegistry.sol` | Owner-curated `(token, oracle-or-priceSource, decimals)` set + native ETH sentinel; `valueOf(wallet)` 18-dec valuation; bounded staleness and non-positive-price guards. |
| `WealthVote.sol` | Governor: `propose` / `castVote` / `refresh` / `finalize`, running-minimum weights, opt-in fee gate, attested-weight path, per-voter active-list pruning. |
| `AttestationValuer.sol` | EIP-712 verifier for the M-of-N valuer set behind attested weight. |
| `VoteTallier.sol` | Home-chain aggregator that **sums** per-chain finalized tallies; rejects untrusted messengers, unregistered `(chain, sender)` sources, and double reports. |
| `interfaces/` | `IAggregatorV3` (Chainlink-style feed), `IPriceSource` (DEX-TWAP), `IAttestationValuer` / `Attestation`, `ICrossChainMessenger` + `IMessageReceiver`. |
| `mocks/` | `MockERC20`, `MockAggregator`, `MockTwapPriceSource`, `MockMessenger` — test infrastructure only. |

## Voting lifecycle

1. `propose(descriptionHash, start, end, quorum)` → `id`.
2. During `[start, end]`: `castVote(id, support)`, `support ∈ {Against, For, Abstain}`. Weight is
   `valueOf(msg.sender)` at that instant and must be `> 0`.
3. Any time before close: `refresh(id, voter)` ratchets a voter's weight and the tally down to
   current value. (`refreshWithAttestation` for attested voters.)
4. After `end`: `finalize(id)`. Passes iff `forVotes + abstainVotes ≥ quorum` **and**
   `forVotes > againstVotes`.

## Security & testing

`forge test` — **91 tests across 8 suites**, all green (Foundry, solc 0.8.26, `via_ir`, cancun;
OpenZeppelin v5).

Two invariant suites (stateful fuzzing over cast / dump-assets / drop-price / refresh handlers) hold
the core properties:

- `invariant_talliesEqualSumOfReceipts` — each side's tally always equals the sum of the effective
  weights of the receipts on that side.
- `invariant_effWeightNeverExceedsCurrentValue` — after refresh, a voter's effective weight never
  exceeds their live `valueOf` (weight ≤ current value).
- `invariant_attestedTalliesEqualSumOfReceipts` and `invariant_attestedWeightNeverExceedsCastWeight`
  — the same tally-integrity and running-minimum discipline hold on the attested path, behind the
  fee gate.

Unit suites cover the flash-value headline directly (vote big → move assets out → `refresh` collapses
weight and tally; re-acquire does not restore), plus window/double-vote/quorum outcomes, mixed
feed-and-TWAP valuation, fee-gate accounting (native and ERC20 fees forwarded exactly, contract holds
nothing), the full attestation verification path (expired, insufficient/duplicate/unsorted signers,
replayed nonce, wallet mismatch, disabled path), and cross-chain aggregation (aggregate == sum;
untrusted messenger, unregistered chain/sender, and double report all rejected).

**Mutation-checked.** The core rules are verified by breaking them and watching tests fail:

- Flipping `refresh`'s reduce-only guard `if (current < old)` to `>` (letting weight *rise*) fails
  **8 tests**, including both flash-value tests and the weight-≤-value invariant.
- Weakening `_consumeAttestation`'s replay guard `if (att.nonce <= current)` to `<` (letting a nonce
  be reused) fails `test_replayedNonceReverts`.

## Honest trust boundaries

These are the shape of the design, not fine print. Read them before adopting.

- **Only registered, oracle-priced assets count.** A wallet's holdings of tokens the owner has not
  registered contribute **zero**. The recognized-asset set is a deliberate, owner-governed scope —
  there is no way to value the long tail of on-chain assets trustlessly.
- **Prices are oracle-trusted.** Weight is only as honest as the feeds behind it. The registry guards
  **staleness** and **non-positive prices** (a stale or `≤ 0` answer on a *held* asset reverts) but
  cannot detect a fresh-but-wrong price. Feeds and the asset set are a governance/trust surface. The
  DEX-TWAP path is manipulation-*resistant*, not manipulation-proof: a sufficiently capitalized
  attacker can move a thin pool over the averaging window.
- **The attested valuation path trusts an M-of-N valuer set.** Whoever holds `requiredSignatures` of
  the valuer keys can attest **any** value for **any** wallet. This path deliberately trades
  trustlessness for coverage. It is *mitigated, not eliminated*, by: attestation `expiry`
  (short-lived), the M-of-N threshold, the strictly-increasing nonce (replay guard), the ownership-
  fee gate (only a wallet that paid can spend an attestation), and permissionless **lower**-refresh
  (opponents can cut an inflated weight with a fresher, lower attestation). On-chain `valueOf` weight
  remains fully trustless; only the attested path carries valuer trust.
- **Closing weight depends on someone refreshing.** `refresh` is permissionless and keyed per
  `(proposal, voter)` — there is **no** unbounded loop over all voters anywhere. The min-over-window
  is therefore only as accurate as the last `refresh` before `end`: if a voter's value falls and
  nobody refreshes them before close, the stale higher weight stands. This is incentive-compatible
  (anyone who loses under an inflated tally is motivated to refresh the offenders), but it is an
  explicit assumption, not something the contract enforces on its own. Active-lists
  (`activeProposals`, pruned via `pruneVoter`) make the refreshable set cheap to enumerate off-chain.
- **Cross-chain trusts the bridge.** Aggregated tallies are only as sound as the messenger delivering
  them and the owner-set source allowlist. A dishonest bridge can forge a chain's result. The bridge
  is a **trusted** component, full stop.
- **Plutocratic.** Restated because it matters: this is wealth-weighted governance. It resists Sybil
  and flash-value inflation; it does not resist concentration of wealth.

## Usage

```solidity
// Deploy: registry (owner, staleness window) then the governor over it.
AssetRegistry registry = new AssetRegistry(owner, 1 hours);
WealthVote wv = new WealthVote(registry);

// Register the recognized asset set (owner-only). Chainlink-style feed:
registry.registerAsset(address(dai), IAggregatorV3(daiUsdFeed), 18);
// Native ETH via the NATIVE sentinel (tokenDecimals must be 18):
registry.registerAsset(registry.NATIVE(), IAggregatorV3(ethUsdFeed), 18);
// Or price an asset from an on-chain DEX-TWAP source instead of a feed:
registry.registerAssetWithPriceSource(address(tkn), IPriceSource(twap), 18);

// Create a proposal (start >= now, end > start).
uint256 id = wv.propose(descriptionHash, uint64(block.timestamp), uint64(block.timestamp + 3 days), quorum);

// Vote with live wallet value (support: 0 Against, 1 For, 2 Abstain).
wv.castVote(id, WealthVote.Support.For);

// Anyone can ratchet a voter's weight down to current value before close.
wv.refresh(id, voter);

// After end.
wv.finalize(id);
```

## Build

```bash
forge build
forge test
```

## License

MIT. See [LICENSE](./LICENSE).
