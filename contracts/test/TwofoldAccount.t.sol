// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {TwofoldAccount} from "../src/TwofoldAccount.sol";
import {HashCommitmentVault} from "../src/HashCommitmentVault.sol";

/// Off-chain signer, written independently of the contract's verifier (mirrors cli/src/wots.rs).
library Wots {
    uint256 constant CHAINS = 67;

    function seedOf(bytes32 master) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("twofold-wots-seed", master));
    }

    function secret(bytes32 master, uint256 k, uint256 i) internal pure returns (bytes32) {
        return keccak256(abi.encode(keccak256("twofold-wots-sk"), master, k, i));
    }

    function step(bytes32 seed, bytes32 x, uint256 i, uint256 j) internal pure returns (bytes32) {
        return keccak256(abi.encode(seed, x, i * 256 + j));
    }

    function chainTo(bytes32 seed, bytes32 x, uint256 i, uint256 from, uint256 to) internal pure returns (bytes32) {
        for (uint256 j = from; j < to; j++) {
            x = step(seed, x, i, j);
        }
        return x;
    }

    function pkHash(bytes32 master, uint256 k) internal pure returns (bytes32) {
        bytes32 seed = seedOf(master);
        bytes memory ends;
        for (uint256 i; i < CHAINS; i++) {
            ends = bytes.concat(ends, chainTo(seed, secret(master, k, i), i, 0, 15));
        }
        return keccak256(ends);
    }

    function digitsOf(bytes32 m) internal pure returns (uint256[CHAINS] memory d) {
        uint256 sum;
        for (uint256 i; i < 32; i++) {
            uint8 b = uint8(m[i]);
            d[2 * i] = b >> 4;
            d[2 * i + 1] = b & 0x0f;
            sum += 30 - (b >> 4) - (b & 0x0f);
        }
        d[64] = sum / 256;
        d[65] = (sum / 16) % 16;
        d[66] = sum % 16;
    }

    function sign(bytes32 master, uint256 k, bytes32 m) internal pure returns (bytes32[CHAINS] memory sig) {
        bytes32 seed = seedOf(master);
        uint256[CHAINS] memory d = digitsOf(m);
        for (uint256 i; i < CHAINS; i++) {
            sig[i] = chainTo(seed, secret(master, k, i), i, 0, d[i]);
        }
    }
}

contract Sink {
    uint256 public got;

    function take(uint256 v) external payable {
        got = v;
    }

    function boom() external pure {
        revert("boom");
    }
}

contract TwofoldAccountTest is Test {
    bytes32 constant MASTER = bytes32(uint256(0x1111111111111111111111111111111111111111111111111111111111111111));
    TwofoldAccount acct;
    Sink sink;
    address bob = makeAddr("bob");
    address relayer = makeAddr("relayer");

    function setUp() public {
        acct = new TwofoldAccount(Wots.seedOf(MASTER), Wots.pkHash(MASTER, 0));
        vm.deal(address(acct), 10 ether);
        sink = new Sink();
    }

    function _signed(uint256 k, address to, uint256 value, bytes memory data)
        internal
        view
        returns (bytes32 next, bytes32[67] memory sig)
    {
        next = Wots.pkHash(MASTER, k + 1);
        sig = Wots.sign(MASTER, k, acct.messageHash(to, value, data, next, k));
    }

    function test_crossLanguageWotsVector() public pure {
        // Same values are asserted in cli/src/wots.rs (wots_vector).
        assert(Wots.seedOf(MASTER) == 0xe5a1500bd799aa5ec7a480a1acb7e5c34dfe0e3085f0a88944417243ead81d91);
        assert(Wots.pkHash(MASTER, 0) == 0x8eabcd2d748de63137e3564bfb03463802af056e25210c4c8f7e3212c520bace);
    }

    function test_executeTransfersAndRotates() public {
        (bytes32 next, bytes32[67] memory sig) = _signed(0, bob, 1 ether, "");
        vm.prank(relayer);
        (bool ok,) = acct.execute(bob, 1 ether, "", next, sig);
        assertTrue(ok);
        assertEq(bob.balance, 1 ether);
        assertEq(acct.nonce(), 1);
        assertEq(acct.pkHash(), next);

        // Second execution with key 1.
        (bytes32 next2, bytes32[67] memory sig2) = _signed(1, address(sink), 0, abi.encodeCall(Sink.take, (42)));
        acct.execute(address(sink), 0, abi.encodeCall(Sink.take, (42)), next2, sig2);
        assertEq(sink.got(), 42);
        assertEq(acct.nonce(), 2);
    }

    function test_replayRejected() public {
        (bytes32 next, bytes32[67] memory sig) = _signed(0, bob, 1 ether, "");
        acct.execute(bob, 1 ether, "", next, sig);
        vm.expectRevert(TwofoldAccount.InvalidSignature.selector);
        acct.execute(bob, 1 ether, "", next, sig);
    }

    function test_submitterCannotChangeSignedFields() public {
        (bytes32 next, bytes32[67] memory sig) = _signed(0, bob, 1 ether, "");
        vm.startPrank(relayer);
        vm.expectRevert(TwofoldAccount.InvalidSignature.selector);
        acct.execute(relayer, 1 ether, "", next, sig);
        vm.expectRevert(TwofoldAccount.InvalidSignature.selector);
        acct.execute(bob, 2 ether, "", next, sig);
        vm.expectRevert(TwofoldAccount.InvalidSignature.selector);
        acct.execute(bob, 1 ether, hex"00", next, sig);
        vm.expectRevert(TwofoldAccount.InvalidSignature.selector);
        acct.execute(bob, 1 ether, "", keccak256("attacker key"), sig);
        vm.stopPrank();
    }

    function test_failedInnerCallStillConsumesKey() public {
        bytes memory data = abi.encodeCall(Sink.boom, ());
        (bytes32 next, bytes32[67] memory sig) = _signed(0, address(sink), 0, data);
        (bool ok, bytes memory ret) = acct.execute(address(sink), 0, data, next, sig);
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSignature("Error(string)", "boom"));
        assertEq(acct.nonce(), 1);
        assertEq(acct.pkHash(), next);

        // Value larger than the balance: inner call fails, key still rotates.
        (bytes32 next2, bytes32[67] memory sig2) = _signed(1, bob, 100 ether, "");
        (ok,) = acct.execute(bob, 100 ether, "", next2, sig2);
        assertFalse(ok);
        assertEq(acct.nonce(), 2);
    }

    function test_zeroNextKeyRejected() public {
        bytes32[67] memory sig = Wots.sign(MASTER, 0, acct.messageHash(bob, 0, "", bytes32(0), 0));
        vm.expectRevert(TwofoldAccount.ZeroPublicKey.selector);
        acct.execute(bob, 0, "", bytes32(0), sig);
        vm.expectRevert(TwofoldAccount.ZeroPublicKey.selector);
        new TwofoldAccount(bytes32(0), bytes32(0));
    }

    function test_digitsMatchIndependentSigner() public view {
        bytes32 m = keccak256("digits");
        uint8[67] memory a = acct.digits(m);
        uint256[67] memory b = Wots.digitsOf(m);
        for (uint256 i; i < 67; i++) {
            assertEq(uint256(a[i]), b[i]);
        }
        // All-zero message: checksum = 64 * 15 = 960 = 0x3c0.
        a = acct.digits(bytes32(0));
        assertEq(a[64], 3);
        assertEq(a[65], 12);
        assertEq(a[66], 0);
    }

    function test_worksAsVaultDepositor() public {
        HashCommitmentVault vault = new HashCommitmentVault();
        bytes32 c = vault.computeCommitment(bytes32(uint256(7)), address(acct), bob, 1 ether, 0);
        bytes memory data = abi.encodeCall(HashCommitmentVault.depositAndCommit, (c));
        (bytes32 next, bytes32[67] memory sig) = _signed(0, address(vault), 1 ether, data);
        (bool ok,) = acct.execute(address(vault), 1 ether, data, next, sig);
        assertTrue(ok);
        assertEq(vault.balances(address(acct), address(0)), 1 ether);
        assertEq(vault.commitments(address(acct)), c);
    }

    function test_receiveEmits() public {
        vm.deal(bob, 1 ether);
        vm.prank(bob);
        (bool ok,) = address(acct).call{value: 1 ether}("");
        assertTrue(ok);
        assertEq(address(acct).balance, 11 ether);
    }

    function test_gas_execute() public {
        (bytes32 next, bytes32[67] memory sig) = _signed(0, bob, 1 ether, "");
        uint256 g = gasleft();
        acct.execute(bob, 1 ether, "", next, sig);
        emit log_named_uint("execute gas (excl. calldata)", g - gasleft());
    }

    function testFuzz_signVerify(bytes32 m) public view {
        bytes32[67] memory sig = Wots.sign(MASTER, 0, m);
        assertEq(acct.recoverPkHash(m, sig), Wots.pkHash(MASTER, 0));
    }

    function testFuzz_tamperedSignatureRejected(bytes32 m, uint8 idx, bytes32 junk) public view {
        bytes32[67] memory sig = Wots.sign(MASTER, 0, m);
        uint256 i = idx % 67;
        vm.assume(junk != sig[i]);
        sig[i] = junk;
        assertTrue(acct.recoverPkHash(m, sig) != Wots.pkHash(MASTER, 0));
    }

    function testFuzz_signatureDoesNotCoverOtherMessage(bytes32 m, bytes32 other) public view {
        vm.assume(m != other);
        bytes32[67] memory sig = Wots.sign(MASTER, 0, m);
        assertTrue(acct.recoverPkHash(other, sig) != Wots.pkHash(MASTER, 0));
    }
}
