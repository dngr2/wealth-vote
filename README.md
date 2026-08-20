# WealthVote — non-custodial, wealth-weighted voting

> The value of the wallet is the proof of stake.

A wallet votes with weight equal to the **oracle-priced value of the assets it holds** — no
deposit, no staking, no custody. Weight is re-checked over the voting window and pinned to the
**minimum value the wallet sustains from the moment it votes until the proposal closes**, so
borrowing assets to inflate value at vote-time buys nothing.

## The model

- **Weight = live wallet value.** `AssetRegistry.valueOf(wallet)` sums `balanceOf(wallet, asset) *
  price(asset)` across an owner-registered set of oracle-priced assets, including native ETH
  (`wallet.balance * ethPrice`), normalized to an 18-decimal USD-ish figure. Nothing is
  transferred to the contract; balances are read where they sit.
- **Sustained minimum, not a snapshot.** `castVote` records the caller's value as its *starting*
  weight. A permissionless `refresh(id, voter)` re-reads the voter's current value and, if it has
  fallen, lowers the recorded weight **and** the running tally to the new value. It never raises.
  The recorded weight is therefore the running minimum over `[cast, close]`.
- **Flash-value resistance.** Borrow a whale's assets, vote `For` with a huge weight, return the
  assets — then anyone (an opponent, a bot) calls `refresh` and your weight collapses to your
  now-real value. Re-acquiring assets afterward does **not** restore the weight for that proposal:
  the minimum already dropped. This is the core defense and it is enforced by a single rule in
  `refresh`: only reduce, never raise (`if (current < old)`).
- **Plutocratic by design.** Weight is proportional to wealth: a richer wallet has a louder vote.
  That is the intended model, stated plainly — not an accident to be apologized for. It is
  Sybil-resistant (splitting a wallet across N addresses does not create value) but it is *not*
  egalitarian, and it is not one-person-one-vote.

## Contracts (`src/`)

| Contract | Role |
| --- | --- |
| `AssetRegistry.sol` | Owner-curated `(token, oracle, decimals)` set + native ETH sentinel; `valueOf(wallet)` 18-dec valuation; bounded staleness guard. |
| `WealthVote.sol` | Governor: `propose` / `castVote` / `refresh` / `finalize`, running-minimum weights, per-voter active-list pruning. |
| `VoteTallier.sol` | Home-chain aggregator that **sums** per-chain finalized tallies; rejects untrusted messengers, unregistered `(chain, sender)` sources, and double reports. |
| `interfaces/` | `IAggregatorV3` (Chainlink-style feed), `ICrossChainMessenger` + `IMessageReceiver`. |
| `mocks/` | `MockERC20`, `MockAggregator`, `MockMessenger` (synchronous delivery) — test infrastructure. |

## Voting lifecycle

1. `propose(descriptionHash, start, end, quorum)` → `id`.
2. During `[start, end]`: `castVote(id, support)` where support ∈ {Against, For, Abstain}. Weight =
   `valueOf(msg.sender)` at that instant (must be > 0).
3. Any time before close: `refresh(id, voter)` ratchets a voter's weight/tally down to current value.
4. After `end`: `finalize(id)`. Passes iff `forVotes + abstainVotes ≥ quorum` **and**
   `forVotes > againstVotes`.

## Gas / liveness note

`refresh` is keyed per `(proposal, voter)` and permissionless — there is **no** unbounded loop over
all voters anywhere in the system. The consequence is that the *closing* weight of a proposal is
only as accurate as the last `refresh` before `end`: if a voter dumps assets and nobody refreshes
them before close, their inflated weight stands. This is incentive-compatible — anyone who loses
under the inflated tally is motivated to call `refresh` on the offending voters near close — but it
is an explicit assumption, not a guarantee the contract can enforce on its own. Voter active-lists
(`activeProposals(voter)`, pruned via `pruneVoter`) exist to make the set of refreshable
`(proposal, voter)` pairs cheap to enumerate off-chain.

## Cross-chain aggregation

Each chain runs its own `WealthVote`. After a proposal finalizes, `reportTally` ships
`(id, for, against, abstain)` through an `ICrossChainMessenger` to a home-chain `VoteTallier`, which
sums the per-chain results into one aggregate. The tallier trusts an owner-set list of bridge
endpoints and an allowlist of `(sourceChainId, sourceSender)` pairs, and records each source once
per proposal. The included `MockMessenger` delivers synchronously for deterministic tests.

## Honest limits / trust assumptions

Read these; they are the shape of the design, not fine print.

- **Only registered, oracle-priced assets count.** A wallet's holdings of arbitrary tokens the
  owner has not registered contribute **zero**. There is no way to value the long tail of on-chain
  assets trustlessly, so the recognized-asset set is a deliberate, owner-governed scope.
- **Prices are oracle-trusted.** Weight is only as honest as the Chainlink-style feeds plugged in.
  A compromised or manipulated feed misprices wealth directly. The registry guards **staleness**
  (an answer older than a bounded `maxStale`, or `≤ 0`, reverts for any *held* asset) but cannot
  detect a fresh-but-wrong price. Feeds and the asset set are a governance/trust surface.
- **Valuation is strict.** If a *held* asset's feed is stale or non-positive, `valueOf` reverts —
  the wallet is never valued off a bad price. A stale feed on an asset a wallet does **not** hold
  never blocks that wallet (zero balances are skipped without reading the oracle). The tradeoff: a
  stale feed can temporarily block `castVote`/`refresh` for wallets holding that asset.
- **Closing weight depends on someone refreshing.** See the gas note above — the min-over-window is
  enforced by permissionless `refresh` calls, not by the contract sweeping voters itself.
- **Cross-chain trusts the bridge.** Aggregated tallies are only as sound as the messenger
  delivering them and the source allowlist. A dishonest bridge can forge a chain's result. The
  bridge is a **trusted** component, full stop.
- **Plutocratic.** Restated because it matters: this is wealth-weighted governance. It resists
  Sybil and flash-loan inflation; it does not resist concentration of wealth, because concentration
  of wealth *is* the weighting.

## Test suite (`test/`)

`forge test` — 49 tests across 4 suites:

- `AssetRegistry.t.sol` — multi-asset/multi-decimal + native valuation, unregistered → 0, stale &
  non-positive price handling, admin guards.
- `WealthVote.t.sol` — cast/tally/window/double-vote/quorum outcomes; the **flash-value headline**
  (vote big → dump → `refresh` collapses weight and tally; re-acquire does not restore); partial
  dump lowers by exactly that asset's value; oracle price move reflected as a decrease only.
- `CrossChain.t.sol` — two governors → one tallier, aggregate == sum; untrusted messenger,
  unregistered chain, unregistered sender, and double report all rejected.
- `WealthVoteInvariant.t.sol` — `For/Against/Abstain` tally always equals the sum of the effective
  weights of the receipts on that side; every `effWeight ≤ voter's current value` after refresh.

A mutation check backs the core rule: flipping `refresh`'s `if (current < old)` to `> ` (letting
weight rise) fails 7 tests, including both flash-value tests.

## Build

```bash
forge build
forge test
```

Foundry, solc 0.8.26, `via_ir`, cancun. OpenZeppelin v5. MIT licensed.

## Expansion (v2): ownership-fee gate, attested cross-chain valuation, DEX-TWAP price source

Three additive features. All original behavior is preserved (the 49 v1 tests are unchanged and
still green); the suite is now 91 tests across 8 suites.

- **Proof-of-ownership fee gate (revenue model).** Opt-in and off by default. When the owner enables
  it (`setRegistration(enabled, feeToken, fee, period, recipient)`), a wallet must `register()` —
  paying a **bounded** fee (native ETH, or a configured ERC20) **from the wallet itself** — before
  `castVote` / `castVoteWithAttestation` will accept it. Paying from the wallet proves control of
  its key; the fee is the monetization. `register()` sets `registeredUntil[wallet] = now + period`
  (renewing while still active **extends** by a full period) and **forwards the fee to
  `feeRecipient` in the same call** — the contract never holds it, and there is **no admin path to
  voter funds**. Registration lapses and must be renewed, so ownership is re-checked regularly. The
  fee is capped by the immutable `MAX_REGISTRATION_FEE` and the period by
  `[MIN_REGISTRATION_PERIOD, MAX_REGISTRATION_PERIOD]`, bounding owner power.
- **Attested cross-chain valuation (any coin / any chain).** Holdings that cannot be priced
  on-chain (arbitrary coins on arbitrary chains, priced off-chain via CMC + block explorers) enter
  weight through a signed `Attestation(wallet, value, srcChainId, nonce, expiry)`. `AttestationValuer`
  (EIP-712) verifies it against an owner-managed **M-of-N valuer set** (`requiredSignatures` distinct
  authorized signers, submitted ascending by address to dedupe). `castVoteWithAttestation` and
  `refreshWithAttestation` require the attestation to be **unexpired**, carry the **threshold** of
  valuer signatures, and use a **strictly-increasing per-wallet nonce** (replay-safe). Attested
  weight is subject to the **same running-minimum**: `refreshWithAttestation` is permissionless, so
  an opponent can submit a fresher, **lower** attestation to cut an inflated weight; a higher one
  never raises it.
- **On-chain DEX-TWAP price source.** `interface IPriceSource { priceOf(token) → (price1e18,
  updatedAt); }`. `AssetRegistry.registerAssetWithPriceSource(...)` prices an asset via an
  `IPriceSource` (e.g. a DEX TWAP oracle) instead of a Chainlink-style feed, under the **same
  staleness and non-positive-price guards**. An asset with a DEX pool can thus be priced trustlessly
  on-chain rather than via a centralized feed. `MockTwapPriceSource` backs the tests.

### v2 trust assumptions (stated plainly)

- **The valuer set is a TRUSTED oracle.** Whoever holds `requiredSignatures` of the valuer keys can
  attest **any** value for **any** wallet. The attested path deliberately **trades trustlessness for
  coverage**. It is mitigated — not eliminated — by: attestation `expiry` (short-lived), the M-of-N
  signature threshold, the strictly-increasing nonce (replay guard), the ownership-fee gate (only a
  wallet that paid can spend an attestation), and permissionless **lower**-refresh (opponents can
  challenge an inflated weight with a fresher, lower attestation). On-chain `valueOf` weight remains
  fully trustless; only the attested path carries valuer trust.
- **The DEX-TWAP source is a price surface.** A TWAP oracle is manipulation-resistant, not
  manipulation-proof; a sufficiently capitalized attacker can move a thin pool over the averaging
  window. It is bounded by the same staleness guard as a feed, and choosing sound pools/sources is a
  governance responsibility, exactly like choosing feeds.
- **Still plutocratic, still bridge-trusting.** v2 changes neither: weight is wealth, and
  cross-chain aggregation remains only as sound as the messenger and the source allowlist.

### v2 tests

- `Registration.t.sol` — unregistered vote reverts; register → vote works; expiry reverts; renew
  extends; native **and** ERC20 fee forwarded exactly (contract holds nothing); fee cap, period
  bounds, zero-recipient and owner-only guards; gate-off backward compatibility.
- `Attestation.t.sol` — valid single- and M-of-N attested votes; expired, wrong/insufficient/
  duplicate signers, replayed nonce, wallet mismatch, and disabled-path all revert; a fresher lower
  attestation lowers weight while a higher one never raises it; the fee gate and the on-chain/attested
  refresh separation are honored; attested weight counts at finalize.
- `PriceSource.t.sol` — an `IPriceSource`-priced asset contributes to `valueOf` (mixed with feed
  assets, across token decimals, tracking price moves); a stale TWAP reverts for a held asset and is
  ignored when the asset is not held; zero price reverts; registration guards.
- `AttestationInvariant.t.sol` — the tally-equals-sum-of-receipts and running-minimum invariants hold
  on the attested path behind the fee gate, exactly as on the on-chain path.

A mutation check backs the attested replay guard: weakening `_consumeAttestation`'s
`if (att.nonce <= current)` to `<` (allowing a nonce to be reused) fails `test_replayedNonceReverts`.
