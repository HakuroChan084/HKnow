# HKnow
An app can custom controller GFN for IOS and ANDROID
Disclaimer: change L-mouse and R-mouse in game to P and 0

## Chế độ trình duyệt (menu tay cầm góc trái trên → "Chế độ trình duyệt")
- **Game (gốc)**: giả Safari trên Mac, không cảm ứng, có tay cầm ảo + chuột. Đây là mặc định.
- **Desktop (giả PC)**: như Game, thêm ép bố cục rộng ≥ 1280px, giả màn hình 1920×1080 nằm ngang,
  bỏ cảm biến xoay/nghiêng, báo chạm màn hình là "chuột". Đổi chế độ sẽ tải lại trang.
  Muốn đổi bề rộng bố cục: sửa `LAYOUT_W` trong `BrowseMode.desktopJS`.

## Chuột thật (GCMouse)
- Cắm/rút chuột lúc đang chạy đều tự nhận, có thông báo trên màn hình.
- Khi game xin khóa chuột (Pointer Lock), app ẩn con trỏ và gửi chuyển động chuột vào trang.
- Có con lăn (đổi vũ khí), độ nhạy và đảo hướng dọc chỉnh trong menu "Chuột".
