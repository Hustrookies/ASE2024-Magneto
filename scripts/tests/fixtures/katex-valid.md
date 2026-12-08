# 数学公式校验的正例：全部应通过

行内公式 $\alpha + \beta$ 与 $\text{pt}$ 都应渲染成功。

块级公式：

$$
\beta(s_i)=\begin{cases}0,&\kappa(s_i)\in\{\text{pt},\text{sd}\}\\[2pt]1,&\kappa(s_i)\in\{\text{cc},\text{cs},\text{un}\}\end{cases}
$$

代码块里的 `$` 不是公式定界符，必须被忽略：

```bash
echo "$HOME 与 $1 都不该被当成公式"
```

行内代码里的 `$x$` 同样必须被忽略。

不带公式的普通段落，含货币符号需转义时才写 \$。
