// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

import "@openzeppelin/contracts/proxy/Clones.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "./TokenImplementation.sol";
import "./LPLocker.sol";

interface ISomniaRouter {
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB, uint256 liquidity);
}

interface ISomniaFactory {
    function getPair(address tokenA, address tokenB) external view returns (address pair);
}

interface IWETH {
    function deposit() external payable;
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address owner) external view returns (uint256);
}

contract TokenFactory {
    using Clones for address;

    address public implementation;
    address public owner;
    ISomniaRouter public router;
    ISomniaFactory public pairFactory;
    address public weth;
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
        router = ISomniaRouter(_router);
        pairFactory = ISomniaFactory(_pairFactory);
        weth = _weth;
        lpLocker = LPLocker(_lpLocker);
        owner = msg.sender;
    }

    function setRouter(address _router) external onlyOwner {
        router = ISomniaRouter(_router);
    }

    function setPairFactory(address _pairFactory) external onlyOwner {
        pairFactory = ISomniaFactory(_pairFactory);
    }

    function setWETH(address _weth) external onlyOwner {
        weth = _weth;
    }

    function createToken(
        string calldata name,
        string calldata symbol,
        uint8 decimals,
        uint256 initialSupply,
        string calldata metadataURI,
        bool autoRenounce
    ) external returns (address) {
        address clone = implementation.clone();
        TokenImplementation(clone).initialize(name, symbol, decimals, initialSupply, address(this), autoRenounce ? address(0) : msg.sender, autoRenounce);

        registry[clone] = TokenInfo({ token: clone, creator: msg.sender, metadataURI: metadataURI, createdAt: block.timestamp, lpLocked: false, lockId: 0 });
        tokensList.push(clone);

        emit TokenCreated(clone, msg.sender, metadataURI);

        uint256 remaining = IERC20(clone).balanceOf(address(this));
        if (remaining > 0) {
            IERC20(clone).transfer(msg.sender, remaining);
        }

        return clone;
    }

    function createTokenAndSeedETH(
        string calldata name,
        string calldata symbol,
        uint8 decimals,
        uint256 initialSupply,
        string calldata metadataURI,
        bool autoRenounce,
        uint256 tokenAmount,
        uint256 baseAmount,
        uint256 lockDurationSeconds
    ) external payable returns (address tokenAddr) {
        require(msg.value == baseAmount, "msg.value mismatch");
        require(weth != address(0), "weth 0");
        require(tokenAmount > 0 && baseAmount > 0, "amounts 0");
        require(initialSupply >= tokenAmount, "insufficient supply for tokenAmount");

        address clone = implementation.clone();
        TokenImplementation(clone).initialize(name, symbol, decimals, initialSupply, address(this), autoRenounce ? address(0) : msg.sender, autoRenounce);

        registry[clone] = TokenInfo({ token: clone, creator: msg.sender, metadataURI: metadataURI, createdAt: block.timestamp, lpLocked: false, lockId: 0 });
        tokensList.push(clone);
        emit TokenCreated(clone, msg.sender, metadataURI);

        // Wrap ETH into WETH
        IWETH(weth).deposit{value: baseAmount}();

        // Approve router
        IERC20(clone).approve(address(router), tokenAmount);
        IERC20(weth).approve(address(router), baseAmount);

        (,, uint256 liquidity) = router.addLiquidity(clone, weth, tokenAmount, baseAmount, 0, 0, address(this), block.timestamp + 600);

        address pair = pairFactory.getPair(clone, weth);
        uint256 lockId = 0;
        if (pair != address(0) && lockDurationSeconds > 0) {
            IERC20(pair).approve(address(lpLocker), liquidity);
            lockId = lpLocker.lockLP(pair, liquidity, lockDurationSeconds);
            registry[clone].lpLocked = true;
            registry[clone].lockId = lockId;
        }

        emit LiquidityAdded(clone, weth, liquidity, lockId);

        uint256 remaining = IERC20(clone).balanceOf(address(this));
        if (remaining > 0) {
            IERC20(clone).transfer(msg.sender, remaining);
        }

        return clone;
    }

    function seedLiquiditySeparate(
        address token,
        address baseTokenAddr,
        uint256 tokenAmount,
        uint256 baseAmount,
        uint256 lockDurationSeconds
    ) external returns (uint256 lockId, address pairAddr, uint256 liquidityOut) {
        require(token != address(0) && baseTokenAddr != address(0), "zero addr");
        require(tokenAmount > 0 && baseAmount > 0, "amounts 0");

        TokenInfo storage info = registry[token];
        require(info.token != address(0), "token not registered");
        require(info.creator != address(0), "no creator");

        IERC20(baseTokenAddr).transferFrom(msg.sender, address(this), baseAmount);
        require(IERC20(token).balanceOf(address(this)) >= tokenAmount, "factory token balance insufficient");

        IERC20(token).approve(address(router), tokenAmount);
        IERC20(baseTokenAddr).approve(address(router), baseAmount);

        (uint256 amountA, uint256 amountB, uint256 liquidity) = router.addLiquidity(
            token,
            baseTokenAddr,
            tokenAmount,
            baseAmount,
            0,
            0,
            address(this),
            block.timestamp + 600
        );

        address pair = pairFactory.getPair(token, baseTokenAddr);
        uint256 _lockId = 0;
        if (pair != address(0) && lockDurationSeconds > 0) {
            IERC20(pair).approve(address(lpLocker), liquidity);
            _lockId = lpLocker.lockLP(pair, liquidity, lockDurationSeconds);
            registry[token].lpLocked = true;
            registry[token].lockId = _lockId;
        }

        uint256 remaining = IERC20(token).balanceOf(address(this));
        if (remaining > 0) {
            IERC20(token).transfer(info.creator, remaining);
        }

        return (_lockId, pair, liquidity);
    }

    function totalTokens() external view returns (uint256) {
        return tokensList.length;
    }
    function tokenAt(uint256 i) external view returns (address) {
        return tokensList[i];
    }
}