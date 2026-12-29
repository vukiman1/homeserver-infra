# Bàn giao: homeserver-infra (29/11/2026)

Server đã được quản lý bằng code. Chỉ còn vài việc kiểm tra và dọn dẹp.

## Đọc trước

1. Thiết kế: `docs/superpowers/specs/2026-11-27-homeserver-infra-design.md`
2. Kế hoạch: `docs/superpowers/plans/2026-11-27-homeserver-infra.md`
3. Sổ tiến độ, quyết định và lỗi nhỏ để lại: `.superpowers/sdd/2026-11-27-homeserver-infra/progress.md` (chỉ có trên máy đã làm, không nằm trong git)

## Quy tắc làm việc

- Trả lời bằng tiếng Việt; code, commit, PR bằng tiếng Anh.
- Không commit, push, tạo PR khi chưa được yêu cầu. Không ghi công Claude.
- Mỗi bước thay đổi server hoặc Cloudflare phải hỏi trước.
- Không in secret, không yêu cầu dán secret vào chat. Repo này **public**.

## Tình trạng

| Thứ | Trạng thái |
|---|---|
| Apps | Beszel, `cloudflared`, Dozzle, FileBrowser, Homepage, Udemy Studio |
| Domain | `beszel.kimanlab.online`, `dozzle.kimanlab.online`, `files.kimanlab.online`, `home.kimanlab.online`, `studio.kimanlab.online`, đăng nhập Google hoặc mã gửi qua email |
| Tunnel | `homeserver-iac` |
| Backup | R2, hằng ngày 03:00; đã backup và restore thử đạt |
| Firewall | `ufw` bật: cho giao diện Tailscale và SSH từ LAN |
| Giám sát | Healthchecks (heartbeat, backup), Beszel |
| Reboot | Đã thử, mọi thứ tự chạy lại; deploy lần hai `changed=0` |

## Còn lại

- [ ] Xoá tunnel cũ `homeserver` trên Cloudflare (chủ máy tự làm).
- [ ] Thử SSH từ LAN tới IP của server trong mạng nhà (hiện là `192.168.1.38`, router cấp tự động).
- [ ] Thử cảnh báo Healthchecks bằng cách tạm dừng heartbeat.
- [ ] Đặt cảnh báo trong Beszel.
- [ ] Merge PR #1.
- [ ] Bảo dưỡng cụm tản nhiệt, rồi thử nâng lại `CPU_MAX_PERCENT` trong `apply-hardware-limits`.
- [ ] Tuỳ chọn: cài Renovate app, bật secret scanning và push protection.

## Vận hành

| Việc | Lệnh |
|---|---|
| Sửa secrets | `make secrets` |
| Kiểm tra code | `make test`, `make lint` |
| Cloudflare | `make plan`, rồi `make tofu-apply` |
| Server | `make check`, rồi `make deploy` |
| Áp dụng lại firewall | `make deploy ARGS="-e firewall_confirmed=true"` |
| Backup, restore thử | `make backup`, `make restore` |
| Ghi đè bằng backup | `make restore APPLY=1` (hỏi xác nhận) |
| Test trên máy ảo | `make vm-test`, `make vm-test-fresh`, `make vm-test-adoption` |
| App tự phát hành | `make releases`; `make release-pin APP=<name> REF=sha-1a2b3c4`; `make release-unpin APP=<name>`; `make release-retry APP=<name>` |

Thêm app: tạo `apps/<name>/compose.yaml` (ghim phiên bản, network `tunnel` external), khai báo trong `apps.yaml`, rồi `make test`, `make plan`, `make tofu-apply`, `make deploy`.

Thêm app có repo và image riêng (xem [thiết kế](superpowers/specs/2026-12-16-release-apps-design.md)):

1. Trong repo của app: compose dùng `${RELEASE_IMAGE}` cho image của app, service được expose gắn vào network `tunnel` (external) với alias bằng tên trong `expose.service`; thêm public key của `RELEASE_AGE_KEY` vào `.sops.yaml` rồi `sops updatekeys` file env; image có nhãn `org.opencontainers.image.revision`.
2. Ở đây: khai báo `release` (và `databases` nếu có) trong `apps.yaml`, rồi `make test`, `make plan`, `make tofu-apply`, `make deploy`.
3. Hostname thuộc zone khác: token Cloudflare cần quyền DNS trên zone đó.

Public key của `RELEASE_AGE_KEY` (đưa vào `.sops.yaml` của repo app): `age1e6dee46u22pat6dnty50nk8w3gnp4hkju39ea349xuu0g0242gcs593cur`.

## Cẩn thận

- Khoá `~/.config/sops/age/keys.txt` mất là không giải mã được secrets; lộ thì phải đổi toàn bộ token và mật khẩu.
- Không dùng `restore_first=true` trên server đang có dữ liệu.
- Video của Udemy Studio không được backup vì quá nặng, chỉ có database và phụ đề. Mất ổ đĩa là phải tải lại video.
- Cổng của container chỉ nhận kết nối từ Tailscale, nhờ `restrict-published-ports.service`. `ufw` không chặn được các cổng này.
- `hardware-limits.service` giới hạn CPU 75%, dùng chế độ quạt `cool` và chỉ sạc pin tới 80%, áp dụng lại mỗi lần bật máy. Không giới hạn thì nén video làm CPU lên trên 90°C.
- Beszel và Dozzle tin email trong header `Cf-Access-Authenticated-User-Email` mà Cloudflare gắn vào. Beszel chỉ tin header từ network `tunnel`, qua Tailscale vẫn đòi mật khẩu Beszel. Dozzle không lọc được nguồn header nên không mở cổng nào.
- Homepage không có đăng nhập riêng nên không mở cổng, chỉ vào qua `home.kimanlab.online`. Nó đọc Docker qua `docker-proxy`, proxy chỉ nhận kết nối từ container `homepage` và chỉ cho liệt kê container và đọc số liệu CPU, RAM, mạng. Proxy chạy quyền root vì chỉ root và nhóm docker mở được socket của Docker.
- FileBrowser chỉ vào qua `files.kimanlab.online`. Nó tin email trong header của Cloudflare như Dozzle, nên không mở cổng nào. Email nào được Cloudflare cho vào đều đọc, ghi và xoá được mọi file trên ổ rời.
- Ổ cứng rời (NTFS) tự mount vào `/srv/drives/hdd` khi cắm, và **không được backup**. Trước khi rút phải chạy `sudo systemctl stop srv-drives-hdd.mount`. Rút ngang thì ổ bị đánh dấu dirty và không tự mount lại; chạy `chkdsk /f` trên Windows, hoặc `sudo ntfsfix -d` nếu chấp nhận rủi ro.
- Hộp ổ cứng rời (Realtek `0bda:9201`) bị rớt kết nối khi chạy UAS, nên `/etc/modprobe.d/external-drive.conf` ép dùng `usb-storage`. Nếu vẫn rớt thì đổi cáp hoặc hộp.
- Cấu hình Homepage nằm ở `apps/homepage/config/`. Sửa file nào thì deploy tạo lại container Homepage.
- `make check` chỉ cho thấy thay đổi file, không báo trước container bị tạo lại.
- Route của tunnel không xoá được bằng OpenTofu.
- SSH qua Tailscale thỉnh thoảng đòi xác thực trên trình duyệt (check mode).
- Image private từ GHCR: code chưa có phần đăng nhập registry. App tự phát hành cũng vậy: repo chuyển private thì để package GHCR public, hoặc thêm đăng nhập.
- App tự phát hành: ai push được vào nhánh của app là chạy được container bất kỳ trên server, kể cả mount thư mục của máy. Chỉ khai báo repo mình kiểm soát.
- Bản phát hành hỏng được ghi lại và bỏ qua; `make releases` cho thấy lỗi. Database của app được dump vào `~/apps/<name>/backup/` trước mỗi lần backup; restore là bước tay bằng `pg_restore --clean --if-exists`.
- App `claude` dùng một fine-grained token của `vukiman1` cho mọi repo, nên ghi được cả vào các repo deploy lên server. `apps/claude/config/CLAUDE.md` dặn Claude chỉ merge khi chủ máy yêu cầu và CI đạt, không merge `homeserver-infra` và `claude-home-server`; đó là lời dặn, không phải khoá cứng. Đừng cấp thêm quyền Administration hay Workflows. Volume đăng nhập không được backup; đăng nhập lại bằng `docker exec -it claude claude-setup`.
- Lệnh `gh` cho repo này cần `GH_TOKEN=$(gh auth token --user vukiman1)`.
