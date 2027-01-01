# PoHe (Power Of Human)

Phần mềm lập và vận hành công ty gồm các nhân viên AI. Kho này chứa bản phát hành đã biên dịch mới nhất: **2027.01.01-1**.

## Tải và cài

Vào mục [Releases](https://github.com/anhvt78/P.o.He-for-release/releases/latest):

| Máy của bạn | Tải tệp | Cách cài |
|---|---|---|
| Windows 10, 11 (64 bit) | `PoHe-2027.01.01-1-win64.exe` | Mở tệp rồi làm theo màn hình. Windows có thể hiện cảnh báo vì tệp chưa ký số: chọn «More info» → «Run anyway» |
| Ubuntu 22.04 trở lên, Debian 12 trở lên (x86_64) | `PoHe-2027.01.01-1-linux.tar.gz` | Giải nén, mở cửa sổ lệnh trong thư mục đó, chạy `sudo ./cai-dat.sh` |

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

PoHe học cách tổ chức công ty và hạn mức ngân sách từ Paperclip, chính sách và gửi tin trực tiếp giữa các nhân viên AI từ OpenClaw, hệ thống quản lý nhân viên AI từ Hermes Agent (phần lõi phát triển từ mã nguồn mở của dự án này). Cả ba dùng giấy phép MIT. Dòng bản quyền và vai trò từng dự án: [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). Phần mã mở để nguyên; mã riêng của PoHe được phát hành ở dạng đã biên dịch.
