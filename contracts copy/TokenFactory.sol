// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

/// TokenFactory.sol
import "@openzeppelin/contracts/proxy/Clones.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/utils/Address.sol";
import "./TokenImplementation.sol";
import "./LPLocker.sol";

interface IUniswapV2Router02 {
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint amountADesired,
        uint amountBDesired,
        uint amountAMin,
        uint amountBMin,
        address to,
        uint deadline
    ) external returns (uint amountA, uint amountB, uint liquidity);

    function addLiquidityETH(
        address token,
        uint amountTokenDesired,
        uint amountTokenMin,
        uint amountETHMin,
        address to,
        uint deadline
    ) external payable returns (uint amountToken, uint amountETH, uint liquidity);
}

interface IUniswapV2Factory {
    function getPair(address tokenA, address tokenB) external view returns (address pair);
}

/// @notice Token factory that deploys token clones and optionally seeds liquidity & locks LP tokens.
contract TokenFactory {
    using Clones for address;
    using Address for address;

    address public implementation; // deployed TokenImplementation address used as clone source
    address public owner;
    IUniswapV2Router02 public router;
    IUniswapV2Factory public pairFactory;
    address public weth; // WETH or wrapped native, used for addLiquidityETH pairing detection
    LPLocker public lpLocker;

    struct TokenInfo {
        address token;
        address creator;
        string metadataURI;
        uint256 createdAt;
        bool lpLocked;
        uint256 lockId;
    }

    mapping(address => TokenInfo) public registry;
    address[] public tokensList;

    event TokenCreated(address indexed token, address indexed creator, string metadataURI);
    event LiquidityAdded(address indexed token, address indexed baseToken, uint256 liquidity, uint256 lockId);

    modifier onlyOwner() {
        require(msg.sender == owner, "only owner");
        _;
    }

    constructor(address _implementation, address _router, address _pairFactory, address _weth, address _lpLocker) {
        require(_implementation != address(0), "impl 0");
        implementation = _implementation;
        router = IUniswapV2Router02(_router);
        pairFactory = IUniswapV2Factory(_pairFactory);
        weth = _weth;
        lpLocker = LPLocker(_lpLocker);
        owner = msg.sender;
    }

    function setRouter(address _router) external onlyOwner {
        router = IUniswapV2Router02(_router);
    }

    function setPairFactory(address _pairFactory) external onlyOwner {
        pairFactory = IUniswapV2Factory(_pairFactory);
    }

    function setWETH(address _weth) external onlyOwner {
        weth = _weth;
    }

    /// @notice Create token clone and optionally seed liquidity in one transaction.
    /// The function mints the token supply to the factory (this), so the factory can add liquidity immediately.
    /// After seeding, the factory transfers remaining tokens to the creator.
    /// @param name token name
    /// @param symbol token symbol
    /// @param decimals token decimals
    /// @param initialSupply total supply in smallest units
    /// @param metadataURI IPFS or metadata URI to store in registry
    /// @param autoRenounce if true the token will renounce ownership at initialization
    /// @param seedWithBase whether to add liquidity immediately with base token (ERC20) or native (use addLiquidityETH when useETH=true)
    /// @param tokenAmount amount of token (smallest units) to add as liquidity (must be <= initialSupply)
    /// @param baseAmount amount of base token to add (ERC20 units) or native ETH value (msg.value) when using ETH
    /// @param lockDurationSeconds if >0, lock the LP tokens for this many seconds in LPLocker
    /// @param useETH if true call addLiquidityETH and forward msg.value == baseAmount
    function createTokenAndSeed(
        string calldata name,
        string calldata symbol,
        uint8 decimals,
        uint256 initialSupply,
        string calldata metadataURI,
        bool autoRenounce,
        bool seedWithBase,
        uint256 tokenAmount,
        uint256 baseAmount,
        uint256 lockDurationSeconds,
        bool useETH
    ) external payable returns (address) {
        // 1) deploy clone
        address clone = implementation.clone();

        // 2) initialize clone:
        // mint tokens to this factory (so factory can seed liquidity immediately)
        // set owner_ to msg.sender (or renounce if autoRenounce)
        TokenImplementation(clone).initialize(name, symbol, decimals, initialSupply, address(this), autoRenounce ? address(0) : msg.sender, autoRenounce);

        // 3) register minimal metadata
        registry[clone] = TokenInfo({ token: clone, creator: msg.sender, metadataURI: metadataURI, createdAt: block.timestamp, lpLocked: false, lockId: 0 });
        tokensList.push(clone);

        emit TokenCreated(clone, msg.sender, metadataURI);

        // 4) optionally seed liquidity
        if (seedWithBase) {
            require(tokenAmount > 0 && baseAmount > 0, "amounts 0");
            require(initialSupply >= tokenAmount, "insufficient supply");

            if (useETH) {
                // using native ETH as base: require msg.value == baseAmount
                require(msg.value == baseAmount, "msg.value mismatch");

                // approve router for token
                IERC20(clone).approve(address(router), tokenAmount);

                // addLiquidityETH (factory is caller, tokens are on this contract)
                (,, uint liquidity) = router.addLiquidityETH{value: baseAmount}(clone, tokenAmount, 0, 0, address(this), block.timestamp + 600);

                // find LP pair address
                address pairAddr = pairFactory.getPair(clone, weth);
                if (pairAddr != address(0)) {
                    // Approve lpLocker to pull LP tokens from this factory, then lock
                    IERC20(pairAddr).approve(address(lpLocker), liquidity);
                    uint256 lockId = 0;
                    if (lockDurationSeconds > 0) {
                        lockId = lpLocker.lockLP(pairAddr, liquidity, lockDurationSeconds);
                        registry[clone].lpLocked = true;
                        registry[clone].lockId = lockId;
                    }
                    emit LiquidityAdded(clone, weth, liquidity, lockId);
                } else {
                    // pair not found: still possible (factory created pair when addLiquidityETH ran),
                    // but some routers don't create pair accessible immediately; in that case pairFactory.getPair may still return address.
                }
            } else {
                // base token is assumed ERC20 held/approved by msg.sender. For single-tx flow factory must get base tokens into itself:
                // We need base tokens in factory — either msg.sender transferred ERC20 to factory in a prior tx, or factory pulls them via transferFrom.
                // We will pull base tokens from msg.sender here; so msg.sender must have approved pairFactory to transfer baseAmount to factory.
                // For UX: frontend should first approve baseToken -> factory. Since the clone didn't exist earlier, you must ask user to approve base token to the factory beforehand.
                IERC20 baseToken = IERC20(address(pairFactory)); // placeholder — replace in call below
                revert("ERC20 base single-tx flow not implemented: call seedLiquiditySeparate after approving factory");
            }
        } else {
            // if not seeding, transfer all minted tokens to the creator
            IERC20(clone).transfer(msg.sender, initialSupply);
        }

        // After liquidity seeding (if any) transfer remaining tokens to creator
        // compute remaining: current balance of this contract for clone
        uint256 remaining = IERC20(clone).balanceOf(address(this));
        if (remaining > 0) {
            IERC20(clone).transfer(msg.sender, remaining);
        }

        return clone;
    }

    /// @notice Separate-seed function for ERC20 base tokens (two-step safe flow).
    /// Call this after token creation. Frontend flow:
    /// 1) createToken (no seed) -> returns token address
    /// 2) approve factory for baseToken and token amounts
    /// 3) call seedLiquiditySeparate(token, baseTokenAddr, tokenAmount, baseAmount, lockDuration)
    function seedLiquiditySeparate(
        address token,
        address baseTokenAddr,
        uint256 tokenAmount,
        uint256 baseAmount,
        uint256 lockDurationSeconds
    ) external returns (uint256 lockId, address pairAddr, uint liquidity) {
        require(token != address(0), "token 0");
        require(baseTokenAddr != address(0), "base 0");
        require(tokenAmount > 0 && baseAmount > 0, "amounts 0");

        // transfer base token from caller to this contract
        IERC20(baseTokenAddr).transferFrom(msg.sender, address(this), baseAmount);

        // token must be held by this contract (from initial mint to factory) — ensure token has balance
        require(IERC20(token).balanceOf(address(this)) >= tokenAmount, "factory token balance insufficient");

        // approve router
        IERC20(token).approve(address(router), tokenAmount);
        IERC20(baseTokenAddr).approve(address(router), baseAmount);

        (uint amountA, uint amountB, uint liquidityOut) = router.addLiquidity(
            token,
            baseTokenAddr,
            tokenAmount,
            baseAmount,
            0,
            0,
            address(this),
            block.timestamp + 600
        );

        // find pair and lock lp tokens if requested
        address pair = pairFactory.getPair(token, baseTokenAddr);
        uint256 _lockId = 0;
        if (pair != address(0) && lockDurationSeconds > 0) {
            IERC20(pair).approve(address(lpLocker), liquidityOut);
            _lockId = lpLocker.lockLP(pair, liquidityOut, lockDurationSeconds);
            registry[token].lpLocked = true;
            registry[token].lockId = _lockId;
        }

        // transfer any remaining tokens back to the creator (registry[token].creator)
        address creator = registry[token].creator;
        uint256 remaining = IERC20(token).balanceOf(address(this));
        if (remaining > 0 && creator != address(0)) {
            IERC20(token).transfer(creator, remaining);
        }

        return (_lockId, pair, liquidityOut);
    }


    /// @notice Convenience getter
    function totalTokens() external view returns (uint256) {
        return tokensList.length;
    }

    function tokenAt(uint256 i) external view returns (address) {
        return tokensList[i];
    }
}