# Node.js公式の軽量イメージをベースに使用
FROM node:20-slim

# Git, SSH, curl などの必須ツールをインストール
RUN apt-get update && apt-get install -y \
    git \
    openssh-client \
    curl \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# ここを追記: Claude Codeをグローバルインストール
RUN npm install -g @anthropic-ai/claude-code

# コンテナ内の作業ディレクトリを設定
WORKDIR /workspace

# デフォルトのシェルを bash に設定
CMD ["/bin/bash"]

