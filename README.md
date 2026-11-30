# Paper Shuffle

面向研究者的个人判断台账。每天查看窄方向新论文，先保存读前判断，再核对原文。论文没有验证的问题可以转成实验预测，并在跑完实验后附上证据。

## 自托管

准备一台安装 Docker Compose 的 Linux 主机，把域名解析到主机并开放 `80`、`443`。复制 `.env.example` 为 `.env`，填写 `PAPER_DOMAIN` 和随机的长字母数字 `POSTGRES_PASSWORD`。

```sh
docker compose up -d --build
docker compose exec api python -m server account researcher
```

创建密码后，Windows 和 Android 客户端都用相同的 `https://你的域名`、账号和密码登录。新增研究方向后，可手动触发首轮抓取：

```sh
docker compose exec worker python -m server sync
```

日常更新在北京时间 07:30 开始。配置 `SMTP_HOST`、`SMTP_FROM`、`SMTP_TO` 和服务商要求的凭据即可接收每日邮件，465 端口通常使用 `SMTP_TLS=ssl`，587 端口通常使用 `starttls`。

问答启用后，应用会将当前问题、有限的对话历史和检索片段传给你配置的模型。使用阿里云百炼时可将 `LLM_BASE_URL` 设置为 `https://dashscope.aliyuncs.com/compatible-mode/v1`，并填写可用的 `LLM_MODEL` 和 `LLM_API_KEY`。修改配置后运行 `docker compose up -d`。PDF 保存到私有数据卷，每篇论文的每个版本接受一个解析成功的 PDF，最大 20 MB。扫描件可以查看，全文检索需要文字层。

### 备份与恢复

执行前先停止写入。下面的备份包含数据库和 PDF，可用于同一版本或升级前回滚。备份完成后重新启动服务。

```sh
docker compose stop api worker
docker compose exec -T db pg_dump -U papers -d papers -Fc > papers.pg
docker compose run --rm -T --no-deps --entrypoint tar api -C /data -czf - . > attachments.tar.gz
docker compose start api worker
```

在新部署中先运行 `docker compose up -d db`，将备份恢复到空数据库和空附件卷。完成后启动全部服务并确认两端能打开已保存的预测及 PDF。

```sh
docker compose exec -T db pg_restore -U papers -d papers --exit-on-error < papers.pg
docker compose run --rm -T --no-deps --entrypoint tar api -C /data -xzf - < attachments.tar.gz
docker compose up -d --build
```

## 本地开发

```sh
python -m pip install -r requirements.txt pytest
python -m server migrate
python -m server demo
python -m uvicorn server.app:create_app --factory --host 127.0.0.1 --port 8010
```

演示命令要求空白的本地 SQLite 数据库，创建账号 `demo` 和密码 `paper-shuffle-demo`。从 `client` 目录运行 `flutter pub get`，再运行 `flutter run -d windows --dart-define=PAPER_DEMO=true`。正式构建省略该编译参数。后端测试运行 `python -m pytest`，Flutter 运行 `flutter analyze` 和 `flutter test`。

## 构建与发行

Windows 11 x64 使用 `flutter build windows --release`，再在根目录运行 `./packaging/package-windows.ps1`，由 NSIS 构建带有运行库的安装包。正式发行前用发布证书签署 EXE。Android 10+ 在 `client/android/key.properties` 配置 `storeFile`、`storePassword`、`keyAlias`、`keyPassword`，运行 `flutter build apk --release --target-platform android-arm64 --split-per-abi`。保留签名密钥以便覆盖升级。

发行版包含两端安装包、源码中的同版本 Compose 配置和许可。正式分发前按实际部署与分发渠道核对大陆 APP 备案要求，并验证无 Google 服务设备上的安装与日常流程。

## 许可

项目沿用 MIT 许可。参见 [LICENSE](LICENSE) 与 [第三方依赖](THIRD_PARTY.md)。
