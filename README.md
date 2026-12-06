# BBR-SWAP

## 使用方法

### curl

```sh
curl -fsSL -o /tmp/BBR-SWAP.sh https://raw.githubusercontent.com/david88558855/BBR-SWAP/main/BBR-SWAP.sh && sh /tmp/BBR-SWAP.sh
```

### wget

```sh
wget -qO /tmp/BBR-SWAP.sh https://raw.githubusercontent.com/david88558855/BBR-SWAP/main/BBR-SWAP.sh && sh /tmp/BBR-SWAP.sh
```

> 请勿使用 `curl ... | sh` 或 `wget -qO- ... | sh` 的管道方式执行，脚本会检测标准输入是否为终端，管道方式会导致检测失败并退出。
