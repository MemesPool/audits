// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {FeeTierHook} from "../../src/FeeTierHook.sol";
import {Base} from "../utils/Base.sol";
import {TestToken, MockVerifier} from "../utils/Mocks.sol";

/// Drives the hook through the real PoolManager with random keys and random admin changes, and keeps an
/// independent model of the gating rules. Every initialize attempt is compared with the model.
contract RegistryHandler is Test {
    using PoolIdLibrary for PoolKey;

    IPoolManager internal pm;
    FeeTierHook internal hook;
    MockVerifier internal verifier;
    address internal owner;
    address[] internal assets; // index 0..2 are the initial pair assets, the rest are candidate tokens

    mapping(bytes32 => bool) public initialized;
    bytes32[] public opened;
    uint256 public mismatches;
    uint256 public attempts;
    uint256 public directCallSuccesses;
    mapping(uint256 => uint256) public rejectedBy; // 0 = accepted, 1..8 = rule index in _model

    constructor(IPoolManager pm_, FeeTierHook hook_, MockVerifier verifier_, address owner_, address[] memory assets_) {
        pm = pm_;
        hook = hook_;
        verifier = verifier_;
        owner = owner_;
        assets = assets_;
    }

    function _asset(uint256 i) internal view returns (address) {
        return assets[i % assets.length];
    }

    function _modelEligible(address t) internal view returns (uint8) {
        if (t == address(0) || hook.isBlocked(t)) return 0;
        if (hook.isListed(t)) return 2;
        if (hook.verifier() != address(0) && verifier.answer(t)) return 2;
        return hook.openMode() ? 1 : 0;
    }

    /// Returns 0 when the key should open, otherwise the index of the first rule that rejects it.
    function _model(PoolKey memory key) internal view returns (uint256) {
        if (hook.openingPaused()) return 1;
        uint24 fee = key.fee;
        if (fee == LPFeeLibrary.DYNAMIC_FEE_FLAG) return 2;
        if (fee < hook.minFee() || fee > hook.maxFee()) return 3;
        if ((fee - hook.minFee()) % hook.feeStep() != 0) return 4;
        if (key.tickSpacing != int24(fee / 50)) return 5;
        address c0 = Currency.unwrap(key.currency0);
        address c1 = Currency.unwrap(key.currency1);
        bool p0 = hook.isPairAsset(c0);
        bool p1 = hook.isPairAsset(c1);
        if (!p0 && !p1) return 6;
        uint8 e1 = p0 ? _modelEligible(c1) : 0;
        uint8 e0 = p1 ? _modelEligible(c0) : 0;
        if (e0 == 0 && e1 == 0) return 7;
        if (initialized[PoolId.unwrap(key.toId())]) return 8;
        return 0;
    }

    /// Opening is the action under test, so it has several entry points to dominate the call mix.
    function open(uint256 a, uint256 b, uint256 feeSeed, uint256 spacingSeed, uint256 priceSeed) external {
        _open(a, b, feeSeed, spacingSeed, priceSeed);
    }

    function openPairedWithNative(uint256 b, uint256 feeSeed, uint256 priceSeed) external {
        _open(0, b, feeSeed, 2, priceSeed);
    }

    function openPairedWithErc20(uint256 a, uint256 b, uint256 feeSeed, uint256 priceSeed) external {
        _open(1 + (a % 2), b, feeSeed, 2, priceSeed);
    }

    function _open(uint256 a, uint256 b, uint256 feeSeed, uint256 spacingSeed, uint256 priceSeed) internal {
        address x = _asset(a);
        address y = _asset(b);
        if (x == y) return;
        (address c0, address c1) = x < y ? (x, y) : (y, x);
        // scramble the seeds so that fuzzer dictionary values (0, 1, max) do not dominate the rule mix
        feeSeed = uint256(keccak256(abi.encode(feeSeed)));
        spacingSeed = uint256(keccak256(abi.encode(spacingSeed)));
        uint24 fee;
        if (feeSeed % 8 == 0) fee = LPFeeLibrary.DYNAMIC_FEE_FLAG;
        else if (feeSeed % 8 == 1) fee = uint24(bound(feeSeed, 0, 100_000));
        else fee = uint24(1000 + (feeSeed % 30) * 1000);
        int24 spacing = spacingSeed % 4 == 0
            ? int24(int256(bound(spacingSeed, 1, 32767)))
            : int24(fee == LPFeeLibrary.DYNAMIC_FEE_FLAG ? 60 : fee / 50);
        if (spacing == 0) spacing = 1;
        uint160 sqrtP = uint160(bound(priceSeed, TickMath.MIN_SQRT_PRICE, TickMath.MAX_SQRT_PRICE - 1));
        PoolKey memory key = PoolKey(Currency.wrap(c0), Currency.wrap(c1), fee, spacing, IHooks(address(hook)));

        uint256 reason = _model(key);
        bool expected = reason == 0;
        rejectedBy[reason]++;
        attempts++;
        try pm.initialize(key, sqrtP) {
            if (!expected) mismatches++;
            initialized[PoolId.unwrap(key.toId())] = true;
            opened.push(PoolId.unwrap(key.toId()));
        } catch {
            if (expected) mismatches++;
        }
    }

    function setListed(uint256 i, bool v) external {
        address t = _asset(i);
        if (t == address(0)) return;
        address[] memory a = new address[](1);
        a[0] = t;
        vm.prank(owner);
        hook.setListed(a, v);
    }

    function setBlocked(uint256 i, bool v) external {
        address t = _asset(i);
        if (t == address(0)) return;
        address[] memory a = new address[](1);
        a[0] = t;
        vm.prank(owner);
        hook.setBlocked(a, v);
    }

    function setVerified(uint256 i, bool v) external {
        verifier.set(_asset(i), v);
    }

    /// Unsets the verifier one time in four.
    function toggleVerifier(uint256 seed) external {
        vm.prank(owner);
        hook.setVerifier(seed % 4 == 0 ? address(0) : address(verifier));
    }

    function setOpenMode(bool v) external {
        vm.prank(owner);
        hook.setOpenMode(v);
    }

    /// Pauses one time in four, so that most of the campaign runs unpaused.
    function setPaused(uint256 seed) external {
        vm.prank(owner);
        hook.setOpeningPaused(seed % 4 == 0);
    }

    /// Removes a pair asset one time in four, otherwise adds one.
    function setPairAsset(uint256 i, uint256 seed) external {
        vm.prank(owner);
        hook.setPairAsset(_asset(i), seed % 4 != 0);
    }

    function setGrid(uint256 seed) external {
        vm.prank(owner);
        if (seed % 3 == 0) hook.setFeeConfig(3000, 30000, 1000);
        else if (seed % 3 == 1) hook.setFeeConfig(1000, 30000, 500);
        else hook.setFeeConfig(5000, 25000, 5000);
    }

    function directBeforeInitialize(uint256 a, uint256 b, uint24 fee) external {
        PoolKey memory key = PoolKey(
            Currency.wrap(_asset(a)), Currency.wrap(_asset(b)), fee, int24(fee / 50), IHooks(address(hook))
        );
        try hook.beforeInitialize(msg.sender, key, uint160(1 << 96)) {
            directCallSuccesses++;
        } catch {}
    }

    function openedCount() external view returns (uint256) {
        return opened.length;
    }
}

contract RegistryInvariantTest is Base {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    RegistryHandler internal handler;
    address[] internal assets;

    function setUp() public override {
        super.setUp();
        assets.push(address(0));
        assets.push(address(kntq));
        assets.push(address(montra));
        assets.push(address(meme));
        for (uint256 i = 0; i < 4; ++i) {
            TestToken t = new TestToken("T");
            assets.push(address(t));
            if (i < 2) verifier.set(address(t), true);
        }
        handler = new RegistryHandler(manager, hook, verifier, owner, assets);
        targetContract(address(handler));

        // weight the call mix towards opening pools; admin changes still happen regularly
        bytes4[] memory sel = new bytes4[](21);
        for (uint256 i = 0; i < 4; ++i) {
            sel[3 * i] = RegistryHandler.open.selector;
            sel[3 * i + 1] = RegistryHandler.openPairedWithNative.selector;
            sel[3 * i + 2] = RegistryHandler.openPairedWithErc20.selector;
        }
        sel[12] = RegistryHandler.setListed.selector;
        sel[13] = RegistryHandler.setBlocked.selector;
        sel[14] = RegistryHandler.setVerified.selector;
        sel[15] = RegistryHandler.toggleVerifier.selector;
        sel[16] = RegistryHandler.setOpenMode.selector;
        sel[17] = RegistryHandler.setPaused.selector;
        sel[18] = RegistryHandler.setPairAsset.selector;
        sel[19] = RegistryHandler.setGrid.selector;
        sel[20] = RegistryHandler.directBeforeInitialize.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: sel}));
    }

    /// The hook's decision always matches the independent model of the rules.
    function invariant_decisionsMatchModel() public view {
        assertEq(handler.mismatches(), 0);
    }

    /// Direct calls to beforeInitialize never succeed.
    function invariant_noDirectCalls() public view {
        assertEq(handler.directCallSuccesses(), 0);
    }

    /// Every pool initialized with this hook is registered, and nothing else is.
    function invariant_registryEqualsInitializedSet() public view {
        uint256 n = handler.openedCount();
        assertEq(hook.poolCount(), n);
        for (uint256 i = 0; i < n; ++i) {
            PoolId id = PoolId.wrap(handler.opened(i));
            assertTrue(hook.isRegistered(id));
            assertEq(PoolId.unwrap(hook.poolIdAt(i)), PoolId.unwrap(id));
            (uint160 p,,,) = IPoolManager(address(manager)).getSlot0(id);
            assertGt(p, 0);
        }
    }

    /// Each record rebuilds its own key, sits on the fee to spacing rule and labels a non-native token.
    function invariant_recordsAreConsistent() public view {
        uint256 n = hook.poolCount();
        for (uint256 i = 0; i < n; ++i) {
            PoolId id = hook.poolIdAt(i);
            FeeTierHook.PoolRecord memory r = hook.poolRecord(id);
            assertTrue(r.exists);
            assertTrue(r.token != address(0));
            assertTrue(r.token != r.pair);
            assertEq(r.fee % 50, 0);
            assertEq(int256(r.tickSpacing) * 50, int256(uint256(r.fee)));
            assertTrue(r.fee != LPFeeLibrary.DYNAMIC_FEE_FLAG);
            assertEq(PoolId.unwrap(hook.poolKeyOf(id).toId()), PoolId.unwrap(id));
        }
    }

    /// The hook never holds funds.
    function invariant_hookHoldsNothing() public view {
        assertEq(address(hook).balance, 0);
        for (uint256 i = 1; i < assets.length; ++i) {
            assertEq(TestToken(assets[i]).balanceOf(address(hook)), 0);
        }
    }

    /// Records how many attempts and successful opens each run produced, so a vacuous campaign is visible.
    function afterInvariant() public {
        emit log_named_uint("initialize attempts", handler.attempts());
        emit log_named_uint("pools opened", handler.openedCount());
        for (uint256 r = 1; r <= 8; ++r) {
            emit log_named_uint(string.concat("rejected by rule ", vm.toString(r)), handler.rejectedBy(r));
        }
    }
}
