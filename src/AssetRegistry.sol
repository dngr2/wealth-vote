// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IAggregatorV3} from "./interfaces/IAggregatorV3.sol";
import {IPriceSource} from "./interfaces/IPriceSource.sol";

/// @title AssetRegistry
/// @notice Owner-curated set of oracle-priced assets, and a `valueOf(wallet)` view that
///         returns the total 18-decimal USD-ish value of a wallet's *live* holdings across
///         that set (including native ETH). No custody, no deposits: value is read straight
///         from `balanceOf` / `wallet.balance` and multiplied by an oracle price.
/// @dev TRUST SURFACE: the recognized-asset set and the price feeds behind it are a
///      governance/trust surface. `valueOf` is only as sound as the assets the owner adds
///      and the oracles they point at. Only registered, oracle-priced assets contribute;
///      arbitrary tokens a wallet holds count for nothing.
contract AssetRegistry is Ownable {
    using Math for uint256;

    /// @notice Sentinel token address that represents native ETH in the registry.
    address public constant NATIVE = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    /// @notice Output scale of `valueOf` (18-decimal fixed point).
    uint256 internal constant VALUE_SCALE = 1e18;

    /// @notice Lower / upper bounds on the staleness window (inclusive).
    uint256 public constant MIN_MAX_STALE = 1 minutes;
    uint256 public constant MAX_MAX_STALE = 7 days;

    struct Asset {
        IAggregatorV3 oracle; // Chainlink-style feed (address(0) when priced via priceSource)
        IPriceSource priceSource; // on-chain DEX-TWAP-style source (address(0) when priced via oracle)
        uint8 tokenDecimals; // decimals of the token balance (18 for NATIVE)
        uint8 priceDecimals; // decimals of the price (feed decimals, or 18 for a priceSource)
        bool registered;
        bool usesPriceSource; // true => price via IPriceSource; false => price via IAggregatorV3
    }

    /// @notice Registered asset config keyed by token address (or {NATIVE}).
    mapping(address token => Asset config) public assets;

    /// @notice Iteration list of registered token addresses.
    address[] private _assetList;

    /// @notice Index of each token within `_assetList` (for O(1) swap-and-pop removal).
    mapping(address token => uint256 index) private _assetIndex;

    /// @notice Maximum age (seconds) an oracle answer may have before it is rejected.
    uint256 public maxStale;

    event AssetRegistered(address indexed token, address indexed oracle, uint8 tokenDecimals, uint8 priceDecimals);
    event AssetPriceSourceRegistered(address indexed token, address indexed priceSource, uint8 tokenDecimals);
    event AssetRemoved(address indexed token);
    event MaxStaleUpdated(uint256 oldMaxStale, uint256 newMaxStale);

    error AssetAlreadyRegistered(address token);
    error AssetNotRegistered(address token);
    error ZeroOracle();
    error ZeroPriceSource();
    error InvalidDecimals();
    error InvalidMaxStale(uint256 maxStale);
    error StalePrice(address token, uint256 updatedAt);
    error InvalidPrice(address token, int256 answer);

    /// @param initialOwner Address granted ownership.
    /// @param initialMaxStale Initial staleness window (must be within bounds).
    constructor(address initialOwner, uint256 initialMaxStale) Ownable(initialOwner) {
        _setMaxStale(initialMaxStale);
    }

    // ---------------------------------------------------------------------
    // Owner administration
    // ---------------------------------------------------------------------

    /// @notice Register a recognized asset. Use {NATIVE} as `token` for native ETH.
    /// @param token Token address, or {NATIVE} for ETH.
    /// @param oracle Chainlink-style price feed for the asset.
    /// @param tokenDecimals Decimals of the token balance (must be 18 for {NATIVE}).
    function registerAsset(address token, IAggregatorV3 oracle, uint8 tokenDecimals) external onlyOwner {
        if (assets[token].registered) revert AssetAlreadyRegistered(token);
        if (address(oracle) == address(0)) revert ZeroOracle();
        if (tokenDecimals > 36) revert InvalidDecimals();
        if (token == NATIVE && tokenDecimals != 18) revert InvalidDecimals();

        uint8 priceDecimals = oracle.decimals();
        if (priceDecimals > 36) revert InvalidDecimals();

        assets[token] = Asset({
            oracle: oracle,
            priceSource: IPriceSource(address(0)),
            tokenDecimals: tokenDecimals,
            priceDecimals: priceDecimals,
            registered: true,
            usesPriceSource: false
        });
        _assetIndex[token] = _assetList.length;
        _assetList.push(token);

        emit AssetRegistered(token, address(oracle), tokenDecimals, priceDecimals);
    }

    /// @notice Register a recognized asset priced by an on-chain {IPriceSource} (e.g. a DEX TWAP
    ///         oracle) instead of a Chainlink-style feed. The source returns an 18-decimal price,
    ///         so `priceDecimals` is cached as 18. The same staleness guard applies to its
    ///         `updatedAt`. Use {NATIVE} as `token` for native ETH.
    /// @param token Token address, or {NATIVE} for ETH.
    /// @param source On-chain price source for the asset.
    /// @param tokenDecimals Decimals of the token balance (must be 18 for {NATIVE}).
    function registerAssetWithPriceSource(address token, IPriceSource source, uint8 tokenDecimals) external onlyOwner {
        if (assets[token].registered) revert AssetAlreadyRegistered(token);
        if (address(source) == address(0)) revert ZeroPriceSource();
        if (tokenDecimals > 36) revert InvalidDecimals();
        if (token == NATIVE && tokenDecimals != 18) revert InvalidDecimals();

        assets[token] = Asset({
            oracle: IAggregatorV3(address(0)),
            priceSource: source,
            tokenDecimals: tokenDecimals,
            priceDecimals: 18,
            registered: true,
            usesPriceSource: true
        });
        _assetIndex[token] = _assetList.length;
        _assetList.push(token);

        emit AssetPriceSourceRegistered(token, address(source), tokenDecimals);
    }

    /// @notice Remove a previously registered asset (swap-and-pop).
    /// @param token Token address, or {NATIVE}.
    function removeAsset(address token) external onlyOwner {
        if (!assets[token].registered) revert AssetNotRegistered(token);

        uint256 idx = _assetIndex[token];
        uint256 lastIdx = _assetList.length - 1;
        if (idx != lastIdx) {
            address moved = _assetList[lastIdx];
            _assetList[idx] = moved;
            _assetIndex[moved] = idx;
        }
        _assetList.pop();
        delete _assetIndex[token];
        delete assets[token];

        emit AssetRemoved(token);
    }

    /// @notice Update the staleness window (bounded).
    function setMaxStale(uint256 newMaxStale) external onlyOwner {
        _setMaxStale(newMaxStale);
    }

    function _setMaxStale(uint256 newMaxStale) internal {
        if (newMaxStale < MIN_MAX_STALE || newMaxStale > MAX_MAX_STALE) revert InvalidMaxStale(newMaxStale);
        emit MaxStaleUpdated(maxStale, newMaxStale);
        maxStale = newMaxStale;
    }

    // ---------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------

    /// @notice Total 18-decimal value of `wallet`'s live holdings across all registered assets.
    /// @dev Assets with a zero balance are skipped without reading their oracle, so a stale feed
    ///      on an asset the wallet does not hold never blocks valuation. For a *held* asset, a
    ///      non-positive or stale price reverts (`InvalidPrice` / `StalePrice`) — valuation is
    ///      strict: a wallet is never valued off a bad price. See README for the rationale.
    /// @param wallet Address to value.
    /// @return value Sum of `balance * price` normalized to 18 decimals.
    function valueOf(address wallet) external view returns (uint256 value) {
        uint256 len = _assetList.length;
        for (uint256 i = 0; i < len; ++i) {
            address token = _assetList[i];
            Asset storage a = assets[token];

            uint256 bal = token == NATIVE ? wallet.balance : IERC20(token).balanceOf(wallet);
            if (bal == 0) continue;

            uint256 price = _readPrice(token, a);

            // value += bal * price / 10^priceDecimals / 10^tokenDecimals * 1e18, in two
            // full-precision steps to avoid intermediate overflow.
            uint256 usdScaledByToken = bal.mulDiv(price, 10 ** a.priceDecimals);
            value += usdScaledByToken.mulDiv(VALUE_SCALE, 10 ** a.tokenDecimals);
        }
    }

    /// @notice Fetch and validate the latest price for a held asset, from whichever source the
    ///         asset is configured with. Both paths share the same non-positive and staleness guards.
    function _readPrice(address token, Asset storage a) internal view returns (uint256) {
        uint256 price;
        uint256 updatedAt;
        if (a.usesPriceSource) {
            (price, updatedAt) = a.priceSource.priceOf(token);
            if (price == 0) revert InvalidPrice(token, int256(0));
        } else {
            (, int256 answer,, uint256 feedUpdatedAt,) = a.oracle.latestRoundData();
            if (answer <= 0) revert InvalidPrice(token, answer);
            price = uint256(answer);
            updatedAt = feedUpdatedAt;
        }
        if (updatedAt + maxStale < block.timestamp) revert StalePrice(token, updatedAt);
        return price;
    }

    /// @notice Whether `token` is registered.
    function isRegistered(address token) external view returns (bool) {
        return assets[token].registered;
    }

    /// @notice Number of registered assets.
    function assetCount() external view returns (uint256) {
        return _assetList.length;
    }

    /// @notice Registered token address at `index`.
    function assetAt(uint256 index) external view returns (address) {
        return _assetList[index];
    }

    /// @notice Full list of registered token addresses.
    function allAssets() external view returns (address[] memory) {
        return _assetList;
    }
}
