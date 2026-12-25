# Sepolia deployments

## Current: v0.7.1 (2026-12-25)

Source: commit `f5b40e9` (`dev` @ `56b9b88` with PR #28 merged, plus the version bump in PR #29; tag `v0.7.1-sepolia`). 320 tests passing (Foundry 1.9 prints 300 for the same run, see [TEST_AND_BUILD.md](../TEST_AND_BUILD.md)), `Web3Campaigns` 24,326B (250B headroom). All four contracts verified on Etherscan.

| Contract | Address | Deploy tx |
|---|---|---|
| `Web3Campaigns` (entrypoint) | [`0x478b074558db7Da51Da0E824B290DE66e242556e`](https://sepolia.etherscan.io/address/0x478b074558db7da51da0e824b290de66e242556e) | `0xd81d6299880681191898989590dbc172f55a0f7bc09737e400349ac777674127` (block 12411371) |
| `OnChainRewardModule` | [`0x074185C5c42456bEF86FD6204E80a39f3F2fC8Ca`](https://sepolia.etherscan.io/address/0x074185c5c42456bef86fd6204e80a39f3f2fc8ca) | `0x2d584066e4b24b2818862d74d4bd300ed5429a2f1ac9c2eb34c12b6e43447128` |
| `NFTSettlementModule` | [`0x309c6F03Faf25123C22dbcaf24cD59F3f75cC3d4`](https://sepolia.etherscan.io/address/0x309c6f03faf25123c22dbcaf24cd59f3f75cc3d4) | `0xc1810688f2b007644bccdc48c3e860b1db9d836dcb484502c7504c3ddfb00c4c` |
| `OnChainRewardLib` (linked library, CREATE2) | [`0x343DC5f06aF2F23aFBD33324E089eD01a044D848`](https://sepolia.etherscan.io/address/0x343dc5f06af2f23afbd33324e089ed01a044d848) | `0x7af3e183e542466b058d361f288a9193d2869ac704093da096ea4c7df0b15dbe` |
| `FeeModule` | none (`FEE_BPS` unset: fees disabled) | — |

Wiring txs: `setOnChainRewardModule` `0x53f527f8b39dabc7a7c1fbfd2471e054911235ab31c25a3c7fdeac1d499e2ca0`, `setNFTSettlementModule` `0x12af0ef2345b97b1f3f2f56b443757af9230d79597dfdd8a57435a9459d93573`, `setTreasury` `0xd29c2dedcb45dfcb2e33e623e08c4ab6bc1406e28c1b49c0e2c0fbb68a2243cb`.

**What changed since v0.7.0:** a campaign opens only with a reward in place, the ERC20 reward token is fixed once the campaign is funded, and a reward module takes tiers and points only for campaigns it can settle (PR #28). The ABI gains two errors, `CampaignHasNoReward` and `RewardAlreadyFunded`; no function or event changed. The EIP-712 domain is unchanged (`Web3Campaigns`, version `1`).

**Roles:** as in v0.7.0. One wallet, `0xcCF284b8281dFe66d756EAe86eE93E004cF8612C`, holds `DEFAULT_ADMIN_ROLE`, `MODERATOR_ROLE`, `EMERGENCY_ADMIN`, `SIGNER_ROLE` and `SETTLER_ROLE`, and is the treasury. Split the roles before mainnet.

**Checked on-chain after deploy:** `VERSION()` = "0.7.1"; `paused()` = false; `getCampaignCount()` = 0; `getTreasury()` = the wallet; `getFeeModule()` = `address(0)`; both modules' `WEB3_CAMPAIGNS()` = the entrypoint; the wallet holds the five roles; the three wiring txs succeeded and emitted their events; runtime sizes match the build (24,326B / 4,484B / 5,394B).

## Previous: v0.7.0 (2026-10-27) — superseded, still live

No campaign was created on it. The contracts are immutable, so it keeps running; use v0.7.1.

Source: `dev` @ `5aa3e13` (PRs #23–#26 merged; tag `v0.7.0-sepolia`). 297 tests passing, `Web3Campaigns` 24,142B (434B headroom). All four contracts verified on Etherscan.

| Contract | Address | Deploy tx |
|---|---|---|
| `Web3Campaigns` (entrypoint) | [`0xC562505899faCee1F8f755F009cf6FbA3EA3E8Da`](https://sepolia.etherscan.io/address/0xc562505899facee1f8f755f009cf6fba3ea3e8da) | `0x3a93334f2807b9f79dbb93e209bef9fa3d8027f734749368207b915549e10a84` (block 12006087) |
| `OnChainRewardModule` | [`0xDF0A0dd1459401EB75dBD2B64b9713B59626D19B`](https://sepolia.etherscan.io/address/0xdf0a0dd1459401eb75dbd2b64b9713b59626d19b) | `0x84f8095f49174b7fcefd303786567b16f9dfcadf77f9ef67542621449c830a7c` |
| `NFTSettlementModule` | [`0xeb1229154D92234641000991345Ed725B112dB09`](https://sepolia.etherscan.io/address/0xeb1229154d92234641000991345ed725b112db09) | `0xe6d62d85728f55211368e67f435ef47cf9fb7d90640f1c41754f1005ec3b3331` |
| `OnChainRewardLib` (linked library, CREATE2) | [`0x9d23b4D7FC09BafC193f23469557c6DB7B647016`](https://sepolia.etherscan.io/address/0x9d23b4d7fc09bafc193f23469557c6db7b647016) | `0x0e131160378bfe94b4b48f81ced7674347a546915d3f7141ea4fcb4d7970f09b` |
| `FeeModule` | none (`FEE_BPS` unset: fees disabled) | — |

Wiring txs: `setOnChainRewardModule` `0x3efc3b9d…f1542`, `setNFTSettlementModule` `0xad960ca2…10a84`, `setTreasury` `0x89c6dddb…ca20`.

**Roles:** one wallet, `0xcCF284b8281dFe66d756EAe86eE93E004cF8612C`, holds `DEFAULT_ADMIN_ROLE`, `MODERATOR_ROLE`, `EMERGENCY_ADMIN`, `SIGNER_ROLE` and `SETTLER_ROLE`, and is the treasury (founder decision 2026-10-27: launch fast; split the roles before mainnet). The wallet is an EIP-7702-delegated account (MetaMask smart account).

**Checked on-chain after deploy:** `VERSION()` = "0.7.0"; `paused()` = false; `getCampaignCount()` = 0; `getTreasury()` = the wallet; `getFeeModule()` = `address(0)`; both modules' `WEB3_CAMPAIGNS()` = the entrypoint; the three wiring txs emitted their events.

**Deploy command that worked** (see "Things that will bite you" in [DEPLOYMENT.md](../DEPLOYMENT.md)): `--broadcast --slow --skip-simulation --gas-estimate-multiplier 125`. Two earlier attempts each burned one nonce on a failed `OnChainRewardLib` CREATE2 (out of gas on Foundry's local estimates), with no other effect.

## Previous: v0.6.0 (2026-07-20) — superseded, still live

| Contract | Address |
|---|---|
| `Web3Campaigns` | `0xf0A2Fac02ffBA4A7762f2f0d611253B6C97bB1B3` |
| `OnChainRewardModule` | `0x167475bcB8BE2346A8DFAbdAC017e388B56F35B4` |
| `NFTSettlementModule` | `0xf85Fe37e9dA3Ae5529a39fc47eb6780934f69747` |

The contracts are immutable, so this deployment keeps running. Its known issues are fixed only in v0.7.0 (see [SECURITY_FINDINGS.md](../SECURITY_FINDINGS.md)). Its campaign 8 has 10 USDC escrow claimable back by the host after its grace period (~2026-10-29).
