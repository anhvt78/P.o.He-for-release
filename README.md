# PoHe (Power Of Human)

Phần mềm lập và vận hành công ty gồm các nhân viên AI. Kho này chứa bản phát hành đã biên dịch mới nhất: **2027.01.02-1**.

## Tải và cài

Vào mục [Releases](https://github.com/anhvt78/P.o.He-for-release/releases/latest):

| Máy của bạn | Tải tệp | Cách cài |
|---|---|---|
| Windows 10, 11 (64 bit) | `PoHe-2027.01.02-1-win64.exe` | Mở tệp rồi làm theo màn hình. Windows có thể hiện cảnh báo vì tệp chưa ký số: chọn «More info» → «Run anyway» |
| Ubuntu 22.04 trở lên, Debian 12 trở lên (x86_64) | `PoHe-2027.01.02-1-linux.tar.gz` | Giải nén, mở cửa sổ lệnh trong thư mục đó, chạy `sudo ./cai-dat.sh` |

Nên đối chiếu tệp `.sha256` đi kèm để chắc tệp tải về còn nguyên. Cài xong, mở bảng điều khiển để lập công ty mới hoặc nhập công ty từ tệp `.hpcompany`. Không có giấy phép vẫn dùng được ở mức Miễn phí.

Trên Linux có thể cài thẳng từ kho này:

```bash
git clone --depth 1 https://github.com/anhvt78/P.o.He-for-release.git pohe && cd pohe
sudo bash deploy/install.sh --source "$PWD"
```

## Cập nhật

- Linux: nút «Cập nhật PoHe» trong bảng điều khiển.
- Windows: tải tệp cài của bản mới rồi mở lên. Dữ liệu công ty được giữ nguyên.

Hướng dẫn đầy đủ cho Linux: [deploy/README.md](deploy/README.md).

## Nguồn cảm hứng và lời cảm ơn

PoHe kết hợp thế mạnh của ba dự án mã mở. Ba chữ đầu P, O, H cũng là chữ cái đầu của ba dự án này:

| Dự án | PoHe học hỏi điều gì |
|---|---|
| **[Paperclip](https://github.com/paperclipai/paperclip)** | Cách tổ chức công ty: cơ cấu phòng ban, vai trò, mục tiêu và hạn mức ngân sách |
| **[OpenClaw](https://github.com/openclaw/openclaw)** | Chính sách cho nhân viên AI và việc gửi tin trực tiếp giữa nhân viên AI với nhau |
| **[Hermes Agent](https://github.com/NousResearch/hermes-agent)** | Hệ thống quản lý nhân viên AI. Phần lõi của PoHe được phát triển từ mã nguồn mở của dự án này |

Từ nền tảng đó, PoHe gộp việc lập công ty, giao việc, phê duyệt, kiểm soát chi phí, trao đổi nội bộ và giám sát vào một hệ thống, phục vụ mô hình công ty gồm các nhân viên AI.

Xin cảm ơn các tác giả và cộng đồng của ba dự án. Cả ba dùng giấy phép MIT; dòng bản quyền đầy đủ nằm trong [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

Phần mềm được phát hành ở dạng đã biên dịch.
