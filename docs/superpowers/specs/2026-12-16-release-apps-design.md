# App tự phát hành: thiết kế

## Mục đích

Chạy trên homeserver những app có repo, CI và image riêng (đầu tiên là backend `tuvimienphi`), tự cập nhật khi repo của app ra bản mới, mà không cho GitHub quyền vào server. Thêm app thứ hai cùng kiểu chỉ cần một khối khai báo trong `apps.yaml`.

## Mục tiêu

- Merge vào nhánh của app là server tự chạy bản mới trong vài phút.
- Server chỉ đọc: kéo image từ registry, tải file từ GitHub. Không clone repo, không mở cổng, không token GitHub có quyền ghi.
- Env production vẫn nằm mã hoá trong repo của app; server giải mã bằng khoá riêng của nó.
- Một bản phát hành hỏng không thay container đang chạy, và không bị thử lại mỗi lần timer chạy.
- Rollback bằng một lệnh, giữ nguyên tới khi gỡ.
- Database của app nằm trong backup hằng ngày, cùng repo restic, cùng cảnh báo Healthchecks.
- Hostname của app thuộc bất kỳ zone nào trong tài khoản Cloudflare.

## Không làm

- CI đẩy vào server (vẫn giữ quyết định của thiết kế gốc).
- Watchtower, Portainer: không chạy migration theo thứ tự, không đọc env mã hoá.
- Gitea, runner trên server.
- Database ngoài PostgreSQL (khai báo có `engine` để thêm sau).

## Hai loại app

| | App nội bộ (đã có) | App tự phát hành (mới) |
|---|---|---|
| Compose | `apps/<name>/compose.yaml` trong repo này | file trong repo của app |
| Image | ghim phiên bản, Renovate mở PR | tag di động (`latest`); server deploy theo digest |
| Env | biến từ `secrets/prod.sops.yaml` | file sops dotenv trong repo của app |
| Áp dụng | `make deploy` | `homeserver-release` trên server, mỗi 2 phút |

## `apps.yaml`

```yaml
- name: tuvimienphi
  release:
    repository: vukiman1/tuvimienphi
    branch: dev
    image: ghcr.io/vukiman1/tuvimienphi-backend:latest
    compose: docker-compose.prod.yml
    env: prod.enc.env
    env_example: .env.prod.example
    notify: tools/notify-zalo.sh
  databases:
    - service: db
      engine: postgres
  expose:
    hostname: api.xemtuvimienphi.top
    service: tuvimienphi-backend:3000
    access: public
```

- `release` thay cho `apps/<name>/compose.yaml`; một app có đúng một trong hai.
- `env_example`, `hook`, `notify`, `files` không bắt buộc.
- `databases` dùng được cho cả hai loại app.
- `expose.hostname` thuộc zone nào cũng được; OpenTofu tìm zone dài nhất khớp với hostname trong tài khoản và dừng nếu không có.

## `homeserver-release`

Chương trình Python chỉ dùng thư viện chuẩn, chạy bằng root qua `homeserver-release.timer`.

Mỗi lần `sync`, với từng app:

1. Kéo `image` (hoặc bản đang ghim), lấy digest và commit từ nhãn `org.opencontainers.image.revision`. Image không có nhãn đó thì không deploy.
2. Tải file env mã hoá ở đầu `branch`. Bản phát hành là cặp (digest, hash của file env).
3. Đã chạy bản này thì thôi. Bản này từng hỏng thì bỏ qua, chờ image hoặc env mới, hoặc `retry`.
4. Tải compose, hook, notify, `files` và `env_example` đúng commit của image vào thư mục tạm.
5. Giải mã env bằng `sops` và khoá `/etc/homeserver/release-age.key`. Kiểm tra:
   - có đủ key của `env_example`, trừ các key server tự ghi;
   - không đặt `COMPOSE_FILE` (server luôn dùng `compose.yaml`) hay `RELEASE_IMAGE`, `RELEASE_COMMIT` (server ghi);
   - `docker compose config` hợp lệ, cổng publish chỉ bind `127.0.0.1` hoặc Tailscale IP, service được expose có mặt trên network `tunnel` với đúng tên.
6. Giữ khoá `/run/homeserver-backup.lock` (backup đang chạy thì để lần sau), chép bản cũ sang `.previous/`, cài file mới vào `~/apps/<name>/` (compose thành `compose.yaml`, env thành `.env` kèm `RELEASE_IMAGE=<repo>@sha256:…` và `RELEASE_COMMIT`), `docker compose pull`, rồi chạy `hook` hoặc mặc định `docker compose up -d --remove-orphans`.
7. Chờ tối đa 5 phút tới khi mọi container đang chạy và healthy (nếu có healthcheck). Container chạy một lần như `migrate` thoát mã 0 là xong; thoát mã khác, `unhealthy` hay `restarting` là hỏng. Không dùng `up --wait` vì nó coi container chạy một lần là lỗi.
8. Thành công: ghi trạng thái, xoá image cũ cùng nguồn, báo qua `notify`. Hỏng: trả file cũ, `docker compose up -d` lại bản cũ, ghi bản hỏng, báo qua `notify`.

Lỗi mạng (registry, GitHub) chỉ ghi log và để lần sau, không báo, không đánh dấu hỏng.

Lệnh tay: `status`, `sync [app]`, `pin <app> <tag|ref>` (deploy bản đó và dừng tự cập nhật), `unpin <app>`, `retry <app>`.

### Hợp đồng với repo của app

- Compose dùng `${RELEASE_IMAGE}` cho image của chính app và gắn service được expose vào network `tunnel` (external) với alias bằng tên trong `expose.service`.
- Migration là service chạy một lần mà service chính `depends_on` với `condition: service_completed_successfully`; không cần `hook`.
- `hook` (khi cần nhiều hơn `up`) chạy trong `~/apps/<name>`, cùng `.env` của bản mới; thoát khác 0 là hỏng.
- `notify` nhận tin trên stdin, với biến của env app trong môi trường.

## Backup database

Trước khi dừng app và chạy restic, `homeserver-backup` dump từng database khai báo bằng `pg_dump --format=custom` trong chính container, đọc `POSTGRES_USER` và `POSTGRES_DB` của container, ghi `~/apps/<name>/backup/<service>.postgres.dump` (thư mục `0700`, file `0600`). Thư mục đó nằm trong dữ liệu được backup. Dump chỉ thay bản cũ khi thành công. Dump hỏng, kể cả vì app chưa chạy, vẫn backup phần còn lại nhưng Healthchecks báo lỗi.

Backup, restore và `homeserver-release` dùng chung khoá; backup chờ tối đa 15 phút thay vì bỏ cuộc ngay.

Restore database là bước tay sau `make restore APPLY=1`: `pg_restore --clean --if-exists` từ file dump.

## Cloudflare

- Zone của hostname là zone dài nhất trong tài khoản khớp với hostname, nên một subdomain được uỷ quyền thành zone riêng vẫn đúng chỗ. Không còn tên zone viết cứng.
- Token Cloudflare cần quyền đọc zone và sửa DNS trên mọi zone có hostname.
- Một bản ghi do nơi khác tạo (như Terraform của repo app) phải được gỡ khỏi nơi đó trước khi OpenTofu ở đây tạo lại.

## Secrets mới

- `RELEASE_AGE_KEY`: khoá age riêng của server. Public key của nó được thêm vào `.sops.yaml` của từng app tự phát hành. Lộ khoá thì chỉ lộ env của các app đó; thay bằng `age-keygen`, `sops updatekeys` trong repo app và `make deploy`.
- `RELEASE_GITHUB_TOKEN` (không bắt buộc): token chỉ đọc nội dung, khi repo của app chuyển sang private.

## Rủi ro chấp nhận

- `raw.githubusercontent.com` cache tới 5 phút: đổi env có thể chậm vài phút.
- Image `latest` của app không qua Renovate: chất lượng bản phát hành dựa vào CI của repo app.
- Migration đã chạy không được rollback; migration phải tương thích ngược.
- Ai push được vào nhánh của app là chạy được container bất kỳ trên server (compose có thể mount thư mục của máy). Chỉ khai báo repo mình kiểm soát.
- `pin` chỉ ghim image; env vẫn theo nhánh.
