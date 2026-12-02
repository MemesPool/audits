// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";

/// @dev Plain ERC20 used for meme tokens and ERC20 pair assets.
contract TestToken is ERC20 {
    constructor(string memory symbol_) ERC20(symbol_, symbol_) {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract TestNft is ERC721 {
    constructor() ERC721("NFT", "NFT") {}

    function mint(address to, uint256 id) external {
        _mint(to, id);
    }
}

/// @dev Eligibility verifier whose answer is fully controlled by the test.
contract MockVerifier {
    mapping(address => bool) public answer;

    function set(address token, bool ok) external {
        answer[token] = ok;
    }

    function isEligible(address token) external view returns (bool) {
        return answer[token];
    }
}

/// @dev Verifier that returns arbitrary raw bytes, to fuzz how the hook decodes the answer.
contract RawVerifier {
    bytes public payload;
    bool public shouldRevert;

    function set(bytes calldata p, bool r) external {
        payload = p;
        shouldRevert = r;
    }

    fallback() external {
        bytes memory p = payload;
        if (shouldRevert) {
            assembly {
                revert(add(p, 32), mload(p))
            }
        }
        assembly {
            return(add(p, 32), mload(p))
        }
    }
}

/// @dev Verifier that tries to change state (for example to re-enter the PoolManager) while answering.
/// The hook calls it with STATICCALL, so any write makes the call fail and the token counts as not eligible.
contract StateChangingVerifier {
    uint256 public calls;

    function isEligible(address) external returns (bool) {
        calls += 1;
        return true;
    }
}

/// @dev Mimics the launchpad hook read surface used by LaunchStageVerifier:
/// poolKey(bytes32) returns 5 words, poolConfig(bytes32) returns 23 words with
/// exists at word 3, quoteIsCurrency0 at word 4 and stage at word 11.
contract MockLaunchHook {
    mapping(bytes32 => bytes) internal _key;
    mapping(bytes32 => uint256[23]) internal _cfg;

    function register(address launched, address quote, uint256 stage) external returns (bytes32 id) {
        (address c0, address c1) = launched < quote ? (launched, quote) : (quote, launched);
        bytes memory k = abi.encode(c0, c1, uint24(0x800000), int24(200), address(this));
        id = keccak256(k);
        _key[id] = k;
        uint256[23] storage c = _cfg[id];
        c[3] = 1;
        c[4] = c0 == quote ? 1 : 0;
        c[11] = stage;
    }

    function setWord(bytes32 id, uint256 i, uint256 v) external {
        _cfg[id][i] = v;
    }

    function poolKey(bytes32 id) external view returns (bytes memory) {
        bytes memory k = _key[id];
        assembly {
            return(add(k, 32), mload(k))
        }
    }

    function poolConfig(bytes32 id) external view returns (uint256[23] memory) {
        return _cfg[id];
    }
}

/// @dev A launch token exposes hook() and poolId(). This mock lets a test point them anywhere,
/// which is exactly what an attacker deploying a fake token can do.
contract MockLaunchToken is ERC20 {
    address public hook;
    bytes32 public poolId;

    constructor() ERC20("LAUNCH", "LAUNCH") {}

    function set(address h, bytes32 id) external {
        hook = h;
        poolId = id;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
