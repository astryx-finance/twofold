# Twofold

A non-custodial vault for EVM chains (target: Robinhood Chain) where each withdrawal needs **two independent factors**:

1. A transaction signed by the depositor's own account (`msg.sender`).
2. The preimage of the depositor's active `keccak256` commitment: a 32-byte secret salt that stays on the depositor's machine until the moment of withdrawal.

Every withdrawal reveals one salt, increments a per-user nonce and rotates to a new commitment. A leaked account key alone cannot move funds, and a leaked salt alone is useless.

Only hash primitives are used (`keccak256`). There is no server component: salts are generated and stored locally by the Rust CLI.

> Status: MVP, not audited. Use on testnets or with amounts you are prepared to lose.

## Layout

```
contracts/   Foundry project: HashCommitmentVault.sol, TwofoldAccount.sol (experimental), tests, deploy scripts
cli/         Rust CLI `twofold`: salt generation, commitment hashing, calldata encoding, WOTS signing
scripts/     e2e-anvil.sh: full flow against a local anvil node
docs/        design notes (twofold-account.md)
web/         static landing page
```

## How it works

Commitment preimage, identical in Solidity and Rust (`abi.encodePacked`):

```
native: keccak256(salt ‖ depositor ‖ recipient ‖ amount ‖ nonce ‖ vault ‖ chainId)          188 bytes
erc20:  keccak256(salt ‖ depositor ‖ recipient ‖ amount ‖ nonce ‖ vault ‖ chainId ‖ token)  208 bytes
```

- **depositor** binds the salt to one account: copying a revealed salt from the mempool into another account's transaction fails.
- **recipient, amount, token** are fixed when the commitment is created, so the withdrawal cannot be redirected.
- **nonce, vault, chainId** prevent replay across withdrawals, deployments and chains.

A withdrawal takes two transactions. First you announce it, then you reveal the salt in a later block:

```
intent: keccak256(abi.encode(salt, recipient, amount, token, nextCommitment, nonce))     token = 0x0 for native
```

The announcement fixes the next commitment before the salt is public. Without it, someone who holds your private key could copy the salt from your pending reveal and resend it with their own next commitment, taking over the remaining balance. A pending announcement cannot be replaced for 24 hours (`INTENT_TTL`).

Contract rules:

| Function | Rule |
|---|---|
| `depositAndCommit(c)` / `depositErc20AndCommit(t, a, c)` / `setCommitment(c)` | Only while the caller has **no** active commitment. An existing commitment can never be overwritten without the preimage. |
| `deposit(expected)` / `depositErc20(t, a, expected)` | Top-up. Reverts unless the active commitment equals `expected`, so a top-up never lands under a commitment you did not make. |
| `announceWithdrawal(intent)` | Step 1 of a withdrawal. Requires an active commitment; cannot replace a pending announcement younger than 24 hours. |
| `withdrawWithSecret(salt, recipient, amount, next)` | Step 2. Checks the preimage, then that it matches an announcement from an earlier block, bumps nonce, rotates to `next`, then transfers. |
| `withdrawErc20WithSecret(token, salt, recipient, amount, next)` | Same for ERC-20. |
| `next = 0x00…00` | Closes the account. Rejected while any balance remains. |

Plain ETH transfers to the vault revert. ERC-20 deposits credit the amount actually received (fee-on-transfer safe). All state-changing functions are guarded against reentrancy and follow checks-effects-interactions.

## Build and test

Requirements: [Foundry](https://book.getfoundry.sh/getting-started/installation) and [Rust](https://www.rust-lang.org/tools/install) (stable).

```bash
# Contracts (forge-std is a git submodule)
git submodule update --init --recursive
cd contracts
forge test        # unit, fuzz and invariant tests

# CLI
cd ../cli
cargo test
cargo build --release        # binary: cli/target/release/twofold

# Full flow on a local anvil node
cd ..
bash scripts/e2e-anvil.sh
```

The Rust tests and the Foundry tests `test_crossLanguageVector` / `test_crossLanguageIntentVector` check the same fixed vectors (commitment, intent, selectors and calldata, cross-checked with `cast keccak` / `cast calldata`), so the two implementations cannot drift apart without a test failing.

## Using the CLI

```bash
twofold init                       # creates ./.twofold/ (contains a .gitignore with *)

# 1. Commit to your first withdrawal (nonce 0 for a new account)
twofold commit \
  --depositor 0xYOU --recipient 0xRECIPIENT --amount 1000000000000000000 \
  --nonce 0 --chain-id <CHAIN_ID> --vault 0xVAULT
# -> prints the commitment and the record path; the salt is not printed unless --show-salt

# 2. Deposit and register the commitment
cast send 0xVAULT "depositAndCommit(bytes32)" <COMMITMENT> --value 3ether \
  --rpc-url $ROBINHOOD_RPC_URL --account <keystore>

# 3. Optionally check the record against the on-chain value
twofold verify --record .twofold/records/<file>.json \
  --expected $(cast call 0xVAULT "commitments(address)(bytes32)" 0xYOU --rpc-url $ROBINHOOD_RPC_URL)

# 4. Withdraw, creating the record for the next withdrawal (nonce + 1) in one step
twofold encode-withdraw --record .twofold/records/<file>.json \
  --next-recipient 0xRECIPIENT --next-amount 2000000000000000000
# -> prints two calldatas: send the announcement, wait until it is mined, then the reveal
cast send 0xVAULT <ANNOUNCE_CALLDATA> --rpc-url $ROBINHOOD_RPC_URL --account <keystore>
cast send 0xVAULT <CALLDATA> --rpc-url $ROBINHOOD_RPC_URL --account <keystore>

# Top up later (pass the commitment you expect to be active):
cast send 0xVAULT "deposit(bytes32)" <ACTIVE_COMMITMENT> --value 1ether \
  --rpc-url $ROBINHOOD_RPC_URL --account <keystore>

# Last withdrawal (empties the balance):
twofold encode-withdraw --record <next-record.json> --close
```

### Checking state on-chain

```bash
export TWOFOLD_RPC_URL=$ROBINHOOD_RPC_URL
twofold status --record .twofold/records/<file>.json
# or: twofold status --vault 0xVAULT --depositor 0xYOU [--token 0xTOKEN]
```

Shows the on-chain commitment, nonce, balances and any pending announcement. With `--record` it also reports whether that record is ready to use (chain id, commitment and nonce match, balance covers the amount). It only makes read calls (`eth_chainId`, `eth_getCode`, `eth_call`) and never needs the salt or password.

### Dry-running a transaction

```bash
twofold simulate --from 0xYOU --to 0xVAULT --data <announce_calldata or calldata>
```

Runs the call with `eth_call` against the latest block and prints either a gas estimate or the reason it would revert, in plain words (for example `NoAnnouncement: no announcement yet: send step 1 (announceWithdrawal) first`). Nothing is signed or sent. Right after an announcement, simulate the reveal once the next block exists.

### Watching your vault account

```bash
twofold watch --record .twofold/records/<file>.json            # follow new blocks
twofold watch --vault 0xVAULT --depositor 0xYOU --from-block N --once   # scan history once
```

Lists deposits, announcements, withdrawals and commitment changes for one depositor (`eth_getLogs`, read-only). Every intent produced by `encode-withdraw` is appended to `.twofold/intents.jsonl`; an announcement whose intent is not in that file is marked `created_by_this_cli=false`. If you did not send it, someone else may hold your key. They still cannot withdraw without the salt, but a pending announcement blocks a new one for 24 hours. With `--once` the command exits non-zero when it finds such an announcement, so it can run from cron.

### Backup and restore

```bash
twofold backup --out twofold-backup.json
twofold --state-dir .twofold restore --file twofold-backup.json [--dry-run]
```

`backup` packs every record into one file encrypted with a password (Argon2id + XChaCha20-Poly1305). Records that were already encrypted stay encrypted inside it, under their own password. `restore` checks the bundle, writes missing records and never overwrites an existing file. Keep the backup offline; losing both the state dir and the backup means losing access to the deposit.

### Encrypting records

Add `--encrypt` to `commit` (or to `encode-withdraw`) to store the salt encrypted with a password: Argon2id (64 MiB, 3 passes) derives the key, XChaCha20-Poly1305 encrypts the salt, and the ciphertext is bound to the record's commitment. Public fields (vault, nonce, commitment…) stay readable so `status` works without the password.

The password is read from `TWOFOLD_PASSWORD` if set, otherwise prompted. A next record created from an encrypted one is encrypted with the same password automatically. There is no password recovery: a forgotten password is the same as a lost record.

### Other options

`--token <addr>` on `commit` / `--next-token` on `encode-withdraw` for ERC-20, `--next-commitment 0x…` to use a commitment created elsewhere, `--json` for machine-readable output, `--state-dir` to keep records somewhere else (e.g. an encrypted volume).

The CLI never signs or sends transactions. It only prints calldata, so you can sign with `cast`, a hardware wallet or any other signer.

## Twofold Account (experimental, not audited)

A contract wallet controlled only by one-time hash-based signatures (Winternitz, keccak256). It has no ECDSA key, so it does not depend on elliptic-curve cryptography, which large quantum computers are expected to break. Design, costs and limits: [docs/twofold-account.md](docs/twofold-account.md).

```bash
twofold --encrypt account new --name main          # prints seed and initial pk hash
cd contracts && SEED=0x… PK_HASH=0x… forge script script/DeployAccount.s.sol --rpc-url robinhood --broadcast --account deployer
cast send 0xACCOUNT --value 1ether …               # fund it

twofold account sign --name main --account 0xACCOUNT --chain-id <id> --rpc-url $RPC \
  --to 0xRECIPIENT --value 100000000000000000 [--data 0x…]
cast send 0xACCOUNT <calldata> --rpc-url $RPC --account any-funded-eoa
twofold account status --name main --account 0xACCOUNT --rpc-url $RPC
```

- **Each key signs exactly one message.** The CLI records the message before printing the signature, and refuses a second, different message for the same key. The account rotates to the next key on every execution.
- **Anyone can submit the calldata** (your own EOA or a relayer). Nothing that was signed can be changed by the submitter.
- **A failed inner call still uses up the key**, so a signed message can always be included.
- **Back up the key file** with `twofold backup`. After restoring an older backup, sign with `--rpc-url` so the CLI starts from the on-chain nonce.
- **It costs more gas than an ECDSA transfer:** about 260k gas plus 2.2 KB of calldata per execution.
- **It can be a vault depositor.** Then both factors of a vault withdrawal are hash-based.

## Deployments

| Network | Contract | Address | Source |
|---|---|---|---|
| Robinhood Chain mainnet (4663) | HashCommitmentVault | [`0xC7FcF9965eed6E36b9E3E70C33C976e381d41B37`](https://robinhoodchain.blockscout.com/address/0xC7FcF9965eed6E36b9E3E70C33C976e381d41B37) | Sourcify exact match |

Deployed in tx `0xb95dfb701f59658cb55b7488618033bb2bc93fbaab165703d81ab1f5f446f518` (block 131396987) from this repository's `contracts/` at commit `f875900`. The vault has no owner and no admin functions. **Not audited**: use small amounts.

```bash
twofold status --vault 0xC7FcF9965eed6E36b9E3E70C33C976e381d41B37 --depositor 0xYOU --rpc-url https://rpc.mainnet.chain.robinhood.com
```

Twofold Accounts are personal: each user deploys their own (see above).

## Deploying to Robinhood Chain

Take the RPC URL and chain ID from the official Robinhood Chain documentation, then:

```bash
cd contracts
export ROBINHOOD_RPC_URL=<rpc url>
cast wallet import deployer --interactive        # stores the key in an encrypted keystore
forge script script/Deploy.s.sol --rpc-url robinhood --broadcast --account deployer
```

Verify the source on the chain's block explorer and use the deployed address as `--vault`.

## Operational notes

- **Back up `.twofold/records/`.** Losing the record for your active commitment means losing access to the funds: there is no admin, no recovery and no way to reset a commitment without its preimage.
- Records are JSON files, with the salt in plain text unless `--encrypt` is used. On Unix they are created with mode `0600`; on Windows they inherit the folder's permissions, so keep the state directory in a private location.
- Run `twofold status --record <file>` before sending a withdrawal; `ready_to_withdraw: yes` means the transaction will pass the preimage check.
- A salt is revealed when its withdrawal transaction is broadcast. That is expected: it is bound to your address and is single-use. Do not share an active salt before that.
- The commitment fixes recipient and amount ahead of time. If plans change, withdraw the committed amount and set the next commitment to what you need.
- Before creating the next record, check the current nonce: `cast call 0xVAULT "nonces(address)(uint256)" 0xYOU`.
- Check the announcement before you send it. A wrong one blocks a new announcement for 24 hours; after that it can be replaced.
- If your private key leaks, the announcement stops the attacker from swapping the next commitment, but they can still delay you: they can replace your reveal transaction (same nonce, higher fee) or post a junk announcement. They cannot withdraw without the salt. If they keep replacing your reveal for the full 24 hours, the salt is public and they can announce their own withdrawal, so move the funds as soon as you can.
- The CLI refuses the zero address as recipient or token. Records with Argon2 parameters above 512 MiB, 10 passes or 4 lanes are rejected when read.
- Rebasing tokens and tokens whose `balanceOf` changes on its own are not supported: balances are recorded at deposit time.

## License

MIT

## Website (local)

A static landing page lives in `web/` (Vite + TypeScript, no backend, no tracking). The command box in the hero only builds a `twofold status` command in the browser; nothing is sent anywhere. Token address and Pons link are set in `web/src/config.ts`.

```bash
cd web
npm install
npm run dev        # http://127.0.0.1:5173
npm run build      # static output in web/dist
```
