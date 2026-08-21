# WealthVote

**Stake-weighted governance where borrowing tokens to vote does not work — no deposit, no lockup.**

For DAOs and communities that want voting weight tied to real, held wealth. A wallet votes with the
oracle-priced value of the assets it already holds — read from `balanceOf`, never deposited or
locked. That value is the vote.

Every non-custodial design has to answer flash value: borrow a whale's bag, be holding it at the
snapshot, vote, give it back. Snapshot governance targets exactly one block, so it can't. WealthVote
answers with one rule: your recorded weight is the **minimum value your wallet sustains from the
moment you vote until the poll closes**. A permissionless `refresh` lets *anyone* re-price a voter and
ratchet their weight — and the tally — down when the assets leave, and it never raises. Vote big,
move the assets out, and an opponent zeroes you. Re-buy later — too late, the minimum already
dropped. Borrowed weight is worthless because you cannot hold the assets for the whole window for
free.

- **Non-custodial:** weight from `balanceOf`, not from a vault. No admin path to voter funds.
- **Flash-vote resistant:** sustained-minimum weight, enforced by permissionless refresh — the real
  upgrade over one-block snapshot governance.
- **Sybil-resistant:** splitting a wallet doesn't mint value.
- **v2:** opt-in proof-of-ownership fee gate (revenue); M-of-N attested valuation for any coin on any
  chain; on-chain DEX-TWAP price source.
- **Honest about the trade-offs:** plutocratic by design; oracle-, valuer-, and bridge-trusted paths
  are spelled out, not hidden.

91 Foundry tests across 8 suites, invariant- and mutation-checked. MIT.
