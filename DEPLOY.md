# Deploying wealth-vote

`script/Deploy.s.sol` deploys the core stack — `AssetRegistry`, `WealthVote`, and (optionally)
`AttestationValuer` and `VoteTallier`. It only *deploys*; it does not register assets, enable the
fee gate, or wire a bridge. Those are owner actions you take afterwards (see
[Post-deploy steps](#post-deploy-steps)).

> **Unaudited.** This code has not been audited. Deploy to a testnet first and treat any mainnet use
> as at-your-own-risk.

## Constructor arguments (mirrored by the script)

| Contract            | Constructor                                   | Notes                                            |
| ------------------- | --------------------------------------------- | ------------------------------------------------ |
| `AssetRegistry`     | `(address initialOwner, uint256 initialMaxStale)` | `initialMaxStale` must be in `[1 minutes, 7 days]` |
| `WealthVote`        | `(AssetRegistry registry_)`                   | **The broadcaster becomes the owner** (`msg.sender`) |
| `AttestationValuer` | `(address initialOwner)`                      | Optional                                         |
| `VoteTallier`       | `(address initialOwner)`                      | Optional                                         |

## Environment variables

| Var              | Required | Default          | Meaning                                                              |
| ---------------- | -------- | ---------------- | ------------------------------------------------------------------- |
| `PRIVATE_KEY`    | yes      | —                | Deployer key. Its address broadcasts and becomes `WealthVote`'s owner. |
| `OWNER`          | no       | deployer address | `initialOwner` for `AssetRegistry`, `AttestationValuer`, `VoteTallier`. |
| `MAX_STALE`      | no       | `3600` (1 hour)  | `AssetRegistry` initial staleness window, in seconds. Must be `60`–`604800`. |
| `DEPLOY_VALUER`  | no       | `true`           | Set `false` to skip `AttestationValuer`.                            |
| `DEPLOY_TALLIER` | no       | `true`           | Set `false` to skip `VoteTallier`.                                  |

> **Use a dedicated deployer key.** Generate a throwaway key funded with just enough gas for this
> deployment; do not reuse a key that holds real value. Prefer a keystore / hardware signer over a
> raw `PRIVATE_KEY` env var for anything beyond a testnet. Never commit `.env` (it is gitignored).

Example `.env`:

```sh
PRIVATE_KEY=0xabc...   # dedicated deployer key
OWNER=0xYourOwnerOrMultisig
MAX_STALE=3600
DEPLOY_VALUER=true
DEPLOY_TALLIER=true
```

## Deploy command

Testnet first (Sepolia shown):

```sh
forge script script/Deploy.s.sol:Deploy \
  --rpc-url "$SEPOLIA_RPC_URL" \
  --broadcast \
  -vvvv
```

Add Etherscan verification if you have an API key:

```sh
forge script script/Deploy.s.sol:Deploy \
  --rpc-url "$SEPOLIA_RPC_URL" \
  --broadcast \
  --verify --etherscan-api-key "$ETHERSCAN_API_KEY" \
  -vvvv
```

> **On `--verify`:** verification only publishes source for readers; it does not vet the code. If it
> fails (e.g. missing API key), the deployment still succeeds — verify later with
> `forge verify-contract`. Drop `--broadcast` for a dry run.

Every deployed address is logged to the console at the end of the run.

## Post-deploy steps

All of the following are owner-only calls; nothing is enabled by the deploy itself.

1. **Register priced assets** (`AssetRegistry`, owner). A wallet is valued only across registered,
   oracle-priced assets — an empty registry values every wallet at zero.
   - Chainlink-style feed: `registerAsset(token, oracle, tokenDecimals)` — use the `NATIVE`
     sentinel (`0xEeee...EEeE`) for native ETH (`tokenDecimals` must be `18`).
   - On-chain DEX/TWAP source: `registerAssetWithPriceSource(token, source, tokenDecimals)`.
   - Tune the window later with `setMaxStale(seconds)`.
2. **(Optional) Turn on the ownership-fee gate** (`WealthVote`, owner). Off by default. To require a
   paid registration before voting:
   `setRegistration(true, feeToken, fee, period, recipient)` — `feeToken = address(0)` for native
   ETH; `fee <= MAX_REGISTRATION_FEE`; `period` within the contract's min/max; `recipient` non-zero.
3. **(Optional) Enable the attested valuation path** (`WealthVote`, owner). Point it at the valuer:
   `setAttestationValuer(attestationValuerAddress)` (`address(0)` disables). On `AttestationValuer`
   (owner): add signer keys with `setValuer(signer, true)`, then set the M-of-N threshold with
   `setRequiredSignatures(m)`.
4. **(Optional) Wire cross-chain aggregation** (`VoteTallier`, owner). `VoteTallier` only sums
   tallies delivered by a **real bridge messenger** — you must deploy/choose one and connect it:
   `setMessenger(messenger, true)`, then allowlist each reporting source with
   `setSource(srcChainId, srcSender, true)`. Without a trusted messenger wired in, no cross-chain
   tally is ever accepted.

## Trust boundaries (brief but honest)

- **`AssetRegistry`** is only as sound as the assets the owner registers and the oracles behind
  them. A held asset with a bad or stale price makes valuation revert (fail-closed), not lie.
- **`AttestationValuer`** is a *trusted oracle*: anyone holding `requiredSignatures` of the valuer
  keys can attest any value for any wallet. Use a real M-of-N and rotate keys.
- **`VoteTallier`** trusts its messenger and source allowlist; a dishonest bridge can forge tallies.

Choosing the owner (ideally a multisig) and these external dependencies is a governance decision,
not something the deploy script can make safe for you.
