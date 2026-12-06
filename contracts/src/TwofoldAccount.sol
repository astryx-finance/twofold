// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title TwofoldAccount
/// @notice Smart account controlled by a one-time hash-based signature (Winternitz, w = 16) instead of an
///         ECDSA key. Security rests only on keccak256, which is not broken by known quantum algorithms
///         (Grover's search reduces its strength but leaves a wide margin). No lattice cryptography.
///
/// Every call to `execute` is authorised by a Winternitz signature under the current one-time public key and
/// names the hash of the next public key. The key rotates on every execution, so each key signs exactly one
/// message. Anyone may submit a signed message (the owner's own EOA or a relayer); the submitter cannot change
/// anything that was signed.
///
/// Scheme (mirrored in cli/src/wots.rs):
///   step(x, i, j)  = keccak256(abi.encode(SEED, x, i * 256 + j))          chain i, position j
///   chain i        : x_0 = secret, x_{j+1} = step(x_j, i, j), public end x_15
///   pkHash         = keccak256(abi.encodePacked(x_15 of chains 0..66))
///   message digits : 64 base-16 digits of the message hash (high nibble first),
///                    then 3 digits of checksum = sum(15 - d) (big-endian)
///   signature      : for chain i, x_{d_i}; the verifier walks it forward to x_15
///
/// Once a signature has been broadcast, the account behaves as if the key were spent: `execute` does not revert
/// when the inner call fails, so a signed message can always be included and the key always rotates.
contract TwofoldAccount {
    uint256 public constant CHAINS = 67;
    uint256 internal constant MSG_DIGITS = 64;
    uint256 internal constant W_MAX = 15;

    bytes32 public constant EXECUTE_TYPEHASH = keccak256("TwofoldAccount.execute.v1");

    /// @notice Public per-account seed: domain-separates every hash chain from those of other accounts.
    bytes32 public immutable SEED;

    /// @notice Hash of the current one-time public key.
    bytes32 public pkHash;
    /// @notice Number of executed messages; part of every signed message.
    uint256 public nonce;

    event Executed(uint256 indexed nonce, address indexed to, uint256 value, bool success, bytes32 nextPkHash);
    event Received(address indexed from, uint256 amount);

    error ZeroPublicKey();
    error InvalidSignature();

    constructor(bytes32 seed, bytes32 initialPkHash) {
        if (initialPkHash == bytes32(0)) revert ZeroPublicKey();
        SEED = seed;
        pkHash = initialPkHash;
    }

    receive() external payable {
        emit Received(msg.sender, msg.value);
    }

    /// @notice Hash the owner signs for one execution.
    function messageHash(address to, uint256 value, bytes calldata data, bytes32 nextPkHash, uint256 atNonce)
        public
        view
        returns (bytes32)
    {
        return keccak256(
            abi.encode(EXECUTE_TYPEHASH, block.chainid, address(this), atNonce, to, value, keccak256(data), nextPkHash)
        );
    }

    /// @notice Run one call signed with the current one-time key and rotate to `nextPkHash`.
    /// @return success Whether the inner call succeeded. A failed inner call still consumes the key.
    /// @return ret Return or revert data of the inner call.
    function execute(
        address to,
        uint256 value,
        bytes calldata data,
        bytes32 nextPkHash,
        bytes32[CHAINS] calldata signature
    ) external returns (bool success, bytes memory ret) {
        if (nextPkHash == bytes32(0)) revert ZeroPublicKey();
        uint256 n = nonce;
        bytes32 m = messageHash(to, value, data, nextPkHash, n);
        if (recoverPkHash(m, signature) != pkHash) revert InvalidSignature();

        // Effects before the call: a re-entering call needs a signature under the next key.
        pkHash = nextPkHash;
        nonce = n + 1;

        (success, ret) = to.call{value: value}(data);
        emit Executed(n, to, value, success, nextPkHash);
    }

    /// @notice Public-key hash that `signature` implies for `message`. Equals `pkHash` only for a valid signature.
    function recoverPkHash(bytes32 message, bytes32[CHAINS] calldata signature) public view returns (bytes32) {
        uint8[CHAINS] memory d = digits(message);
        bytes32 seed = SEED;
        bytes32[CHAINS] memory ends;
        for (uint256 i; i < CHAINS; ++i) {
            ends[i] = _walk(seed, signature[i], i, d[i]);
        }
        return keccak256(abi.encodePacked(ends));
    }

    /// @notice Base-16 digits of `message` followed by the 3-digit checksum.
    function digits(bytes32 message) public pure returns (uint8[CHAINS] memory d) {
        uint256 m = uint256(message);
        uint256 checksum;
        for (uint256 i; i < MSG_DIGITS; ++i) {
            uint8 v = uint8((m >> (252 - 4 * i)) & 0xf);
            d[i] = v;
            checksum += W_MAX - v;
        }
        d[64] = uint8((checksum >> 8) & 0xf);
        d[65] = uint8((checksum >> 4) & 0xf);
        d[66] = uint8(checksum & 0xf);
    }

    /// @dev Applies step(·, i, j) for j = from .. 14. Uses scratch memory so the loop does not grow memory.
    function _walk(bytes32 seed, bytes32 x, uint256 i, uint256 from) private pure returns (bytes32 out) {
        assembly ("memory-safe") {
            let buf := mload(0x40)
            mstore(buf, seed)
            for { let j := from } lt(j, 15) { j := add(j, 1) } {
                mstore(add(buf, 0x20), x)
                mstore(add(buf, 0x40), add(mul(i, 256), j))
                x := keccak256(buf, 0x60)
            }
            out := x
        }
    }
}
