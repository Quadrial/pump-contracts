// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

/// TokenImplementation.sol
/// Initializable ERC20 clone target (OpenZeppelin upgradeable)
import "@openzeppelin/contracts-upgradeable/token/ERC20/ERC20Upgradeable.sol";
import "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";

contract TokenImplementation is Initializable, ERC20Upgradeable, OwnableUpgradeable {
    uint8 private _decimalsCustom;

    event InitializedToken(address indexed mintTo, address indexed owner, uint256 supply, bool autoRenounce, uint8 decimals);

    /// @notice initialize is called by the factory on the clone instance.
    /// @param name_ token name
    /// @param symbol_ token symbol
    /// @param decimals_ token decimals
    /// @param initialSupply_ total supply in smallest units (use decimals_)
    /// @param mintTo_ address that initially receives the minted supply (factory may pass address(this))
    /// @param owner_ address that will become owner (or ignored if autoRenounce true)
    /// @param autoRenounce_ if true the token will renounce ownership (owner = address(0))
    function initialize(
        string calldata name_,
        string calldata symbol_,
        uint8 decimals_,
        uint256 initialSupply_,
        address mintTo_,
        address owner_,
        bool autoRenounce_
    ) external initializer {
        __ERC20_init(name_, symbol_);
        __Ownable_init();

        _decimalsCustom = decimals_;

        require(mintTo_ != address(0), "mintTo 0");
        _mint(mintTo_, initialSupply_);

        if (autoRenounce_) {
            // Clone's owner is this contract (set by __Ownable_init), so renounce here.
            renounceOwnership();
        } else {
            // Transfer ownership to desired owner_
            require(owner_ != address(0), "owner 0");
            transferOwnership(owner_);
        }

        emit InitializedToken(mintTo_, owner_, initialSupply_, autoRenounce_, decimals_);
    }

    /// @notice override decimals to return the configured decimals
    function decimals() public view virtual override returns (uint8) {
        return _decimalsCustom;
    }
}