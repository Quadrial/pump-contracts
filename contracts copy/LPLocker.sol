// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

/// LPLocker.sol
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract LPLocker is ReentrancyGuard {
    struct Lock {
        address owner;
        address lpToken;
        uint256 amount;
        uint256 unlockTime;
        bool withdrawn;
    }

    uint256 public lockCount;
    mapping(uint256 => Lock) public locks;
    mapping(address => uint256[]) public locksByOwner;

    event Locked(uint256 indexed id, address indexed owner, address indexed lpToken, uint256 amount, uint256 unlockTime);
    event Withdrawn(uint256 indexed id, address indexed owner, uint256 amount);

    /// @notice Lock LP tokens. Caller must approve this contract to pull `amount` before calling.
    function lockLP(address lpToken, uint256 amount, uint256 lockDurationSeconds) external nonReentrant returns (uint256) {
        require(amount > 0, "amount 0");
        require(lockDurationSeconds > 0, "duration 0");
        IERC20(lpToken).transferFrom(msg.sender, address(this), amount);

        uint256 id = ++lockCount;
        uint256 unlockTime = block.timestamp + lockDurationSeconds;
        locks[id] = Lock({ owner: msg.sender, lpToken: lpToken, amount: amount, unlockTime: unlockTime, withdrawn: false });
        locksByOwner[msg.sender].push(id);

        emit Locked(id, msg.sender, lpToken, amount, unlockTime);
        return id;
    }

    /// @notice Withdraw unlocked LP tokens (only owner of lock).
    function withdraw(uint256 id) external nonReentrant {
        Lock storage lk = locks[id];
        require(lk.owner == msg.sender, "not owner");
        require(!lk.withdrawn, "withdrawn");
        require(block.timestamp >= lk.unlockTime, "locked");
        lk.withdrawn = true;
        IERC20(lk.lpToken).transfer(lk.owner, lk.amount);
        emit Withdrawn(id, msg.sender, lk.amount);
    }

    function getLocksOf(address owner) external view returns (uint256[] memory) {
        return locksByOwner[owner];
    }
}