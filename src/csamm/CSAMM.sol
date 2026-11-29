// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @dev 内联最小 IERC20 接口，仅保留 AMM 需要的四个方法
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);

    function balanceOf(address account) external view returns (uint256);

    function transferFrom(address from, address to, uint256 amount)
        external
        returns (bool);

    function approve(address spender, uint256 amount) external returns (bool);
}

/// @title CSAMM —— 恒定和做市商（Constant Sum AMM），存在可被抽干储备的漏洞
/// @notice 现货价格恒为 1:1（扣除 0.3% 手续费），兑换数量与池子储备无关，
///         任何人只要拿得出与储备等量的 tokenIn，就能把对面代币几乎全部换走。
/// @dev 漏洞点：
///      1. 定价 `amountOut = amountIn * 997 / 1000` 完全不参考 reserveIn / reserveOut，
///         没有价格冲击（no slippage），恒定和曲线 x + y = k 允许 1:1 线性兑换；
///      2. `amountIn` 通过 `tokenIn.balanceOf(this) - resIn` 反推，任何直接转入金库的
///         代币都会被当作本次兑换的输入，可被捐赠操纵；
///      3. 只需要 `amountOut <= resOut` 的下界检查，缺少有效边界，大额兑换可以直接掏空一侧储备。
contract CSAMM {
    IERC20 public immutable token0;
    IERC20 public immutable token1;

    uint256 public reserve0;
    uint256 public reserve1;

    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;

    constructor(address _token0, address _token1) {
        token0 = IERC20(_token0);
        token1 = IERC20(_token1);
    }

    function _mint(address _to, uint256 _shares) private {
        totalSupply += _shares;
        balanceOf[_to] += _shares;
    }

    function _burn(address _from, uint256 _shares) private {
        totalSupply -= _shares;
        balanceOf[_from] -= _shares;
    }

    /// @notice 添加流动性，按两种代币数量之和铸造 LP 份额
    function addLiquidity(uint256 _amount0, uint256 _amount1)
        external
        returns (uint256 shares)
    {
        token0.transferFrom(msg.sender, address(this), _amount0);
        token1.transferFrom(msg.sender, address(this), _amount1);

        // 非首次添加时要求按现有储备比例注入
        if (reserve0 > 0 || reserve1 > 0) {
            require(_amount0 * reserve1 == _amount1 * reserve0, "x/y != dx/dy");
        }

        if (totalSupply == 0) {
            // 首笔流动性：份额 = 两种代币数量之和
            shares = _amount0 + _amount1;
        } else {
            shares =
                ((_amount0 + _amount1) * totalSupply) /
                (reserve0 + reserve1);
        }
        require(shares > 0, "shares=0");

        _mint(msg.sender, shares);
        reserve0 = token0.balanceOf(address(this));
        reserve1 = token1.balanceOf(address(this));
    }

    /// @notice 按 LP 份额比例取回两种代币
    function removeLiquidity(uint256 _shares)
        external
        returns (uint256 amount0, uint256 amount1)
    {
        amount0 = (_shares * reserve0) / totalSupply;
        amount1 = (_shares * reserve1) / totalSupply;

        _burn(msg.sender, _shares);
        token0.transfer(msg.sender, amount0);
        token1.transfer(msg.sender, amount1);

        reserve0 = token0.balanceOf(address(this));
        reserve1 = token1.balanceOf(address(this));
    }

    /// @notice 用 `_tokenIn` 兑换另一种代币
    /// @dev 漏洞核心：amountOut 只与 amountIn 有关（恒定和 1:1，扣 0.3% 费），
    ///      与储备多少无关，因此大额兑换没有价格冲击，可把储备换空。
    function swap(address _tokenIn, uint256 _amountIn)
        external
        returns (uint256 amountOut)
    {
        require(
            _tokenIn == address(token0) || _tokenIn == address(token1),
            "invalid token"
        );
        bool isToken0 = _tokenIn == address(token0);
        IERC20 tokenIn = isToken0 ? token0 : token1;
        IERC20 tokenOut = isToken0 ? token1 : token0;
        uint256 resIn = isToken0 ? reserve0 : reserve1;
        uint256 resOut = isToken0 ? reserve1 : reserve0;

        tokenIn.transferFrom(msg.sender, address(this), _amountIn);

        // 用余额差反推输入数量，可被「先转账再 swap」的捐赠操纵
        uint256 amountIn = tokenIn.balanceOf(address(this)) - resIn;

        // 恒定和定价：1:1 兑换，只扣 0.3% 手续费，与储备无关
        amountOut = (amountIn * 997) / 1000;

        require(amountOut <= resOut, "not enough liquidity");

        tokenOut.transfer(msg.sender, amountOut);

        reserve0 = token0.balanceOf(address(this));
        reserve1 = token1.balanceOf(address(this));
    }
}
