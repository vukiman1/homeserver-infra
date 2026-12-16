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
| Apps | Beszel, `cloudflared`, Dozzle, Homepage, Udemy Studio |
| Domain | `beszel.kimanlab.online`, `dozzle.kimanlab.online`, `home.kimanlab.online`, `studio.kimanlab.online`, đăng nhập Google hoặc mã gửi qua email |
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

Thêm app: tạo `apps/<name>/compose.yaml` (ghim phiên bản, network `tunnel` external), khai báo trong `apps.yaml`, rồi `make test`, `make plan`, `make tofu-apply`, `make deploy`.

## Cẩn thận

- Khoá `~/.config/sops/age/keys.txt` mất là không giải mã được secrets; lộ thì phải đổi toàn bộ token và mật khẩu.
- Không dùng `restore_first=true` trên server đang có dữ liệu.
- Video của Udemy Studio không được backup vì quá nặng, chỉ có database và phụ đề. Mất ổ đĩa là phải tải lại video.
- Cổng của container chỉ nhận kết nối từ Tailscale, nhờ `restrict-published-ports.service`. `ufw` không chặn được các cổng này.
- `hardware-limits.service` giới hạn CPU 75%, dùng chế độ quạt `cool` và chỉ sạc pin tới 80%, áp dụng lại mỗi lần bật máy. Không giới hạn thì nén video làm CPU lên trên 90°C.
- Beszel và Dozzle tin email trong header `Cf-Access-Authenticated-User-Email` mà Cloudflare gắn vào. Beszel chỉ tin header từ network `tunnel`, qua Tailscale vẫn đòi mật khẩu Beszel. Dozzle không lọc được nguồn header nên không mở cổng nào.
- Homepage không có đăng nhập riêng nên không mở cổng, chỉ vào qua `home.kimanlab.online`. Nó đọc Docker qua `docker-proxy`, proxy chỉ nhận kết nối từ container `homepage` và chỉ cho liệt kê container và đọc số liệu CPU, RAM, mạng. Proxy chạy quyền root vì chỉ root và nhóm docker mở được socket của Docker.
- Cấu hình Homepage nằm ở `apps/homepage/config/`. Sửa file nào thì deploy tạo lại container Homepage.
- `make check` chỉ cho thấy thay đổi file, không báo trước container bị tạo lại.
- Route của tunnel không xoá được bằng OpenTofu.
- SSH qua Tailscale thỉnh thoảng đòi xác thực trên trình duyệt (check mode).
- Image private từ GHCR: code chưa có phần đăng nhập registry.
- Lệnh `gh` cho repo này cần `GH_TOKEN=$(gh auth token --user vukiman1)`.
