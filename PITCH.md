# WealthVote

**Vote with what you own — no deposit, no lockup. Your weight is the live oracle value of your
wallet, checked all the way to close.**

Most token governance makes you *stake* to vote: lock tokens, get weight, unlock later. WealthVote
drops the custody. It reads what your wallet already holds — registered ERC20s and native ETH —
prices it through Chainlink-style feeds, and that value *is* your vote. Nothing leaves your wallet.

The catch every non-custodial design has to answer is flash value: borrow a whale's bag, vote, give
it back. WealthVote answers it with one rule — your recorded weight is the **minimum value your
wallet sustains from the moment you vote until the poll closes**. A permissionless `refresh` lets
*anyone* re-price a voter and ratchet their weight down when the assets leave. Vote big, dump, and
an opponent zeroes you out. Re-buy later — too late, the minimum already dropped.

- **Non-custodial:** weight from `balanceOf`, not from a vault.
- **Flash-loan resistant:** sustained-minimum weight, enforced by permissionless refresh.
- **Sybil-resistant:** splitting a wallet doesn't mint value.
- **Cross-chain:** per-chain tallies summed by a home-chain aggregator.
- **Honest about it:** plutocratic by design, oracle- and bridge-trusted — spelled out, not hidden.

49 Foundry tests, invariant-checked, MIT.
