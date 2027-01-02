# 開源許可

AppPorts 的實現與文件使用了以下專案。使用或分發時，請遵守各專案的許可證。

## AppPorts {#section-1}

AppPorts 使用 [GNU General Public License v3.0 or later](https://github.com/wzh4869/AppPorts/blob/main/LICENSE)（`GPL-3.0-or-later`）。版權聲明為 Copyright © 2025–2027 AppPorts Contributors，應用圖示由本專案製作。完整的 GNU GPLv3 許可全文隨應用程式一起散布，原始碼副本位於儲存庫根目錄的 `LICENSE`；應用程式「關於」視窗中的「GNU General Public License v3.0」連結指向儲存庫中的同一份文字。

::: figure 在「關於 AppPorts」的「版權與授權」中，可分別開啟 GNU General Public License v3.0、第三方授權說明和隱私政策。
![關於視窗的版權與授權](image:about-licenses)
:::

## 參考的第三方專案 {#section-2}

目錄體積掃描與更新事件觸發等設計思路參考了 [Pearcleaner](https://github.com/alienator88/Pearcleaner)（例如不對目錄使用 Spotlight 估算體積、透過事件觸發檢查更新日誌）。Pearcleaner 以 **Apache 2.0 with Commons Clause** 釋出（原始碼可見的 fair-code 許可，並非 OSI 認可的開源許可）。

AppPorts **未包含、複製或複用任何 Pearcleaner 原始碼**；目前目錄體積遍歷由本專案使用原生 `getattrlistbulk` 獨立實現。此處僅作設計思路致謝與來源說明。

外部應用清理中的本機殘留發現邊界與分層預設勾選安全思路（例如快取與自身識別資料預設勾選、瀏覽器資料/遊戲存檔/虛擬機預設保留、區分獨立命令列工具與系統公共目錄唯讀覆核）參考了 [Mole](https://github.com/tw93/Mole)。Mole 開源命令列版以 **GNU General Public License v3.0**（`GPL-3.0`）釋出。

AppPorts **未包含、複製或複用任何 Mole 原始碼**；殘留識別、存活副本守衛、受管資料協同與垃圾桶清理均基於 AppPorts 現有架構以 Swift 獨立實現。此處僅作設計思路致謝與來源說明。

## 應用內的第三方程式碼 {#third-party-code}

完全磁碟訪問權限引導中的圖示拖曳與浮動視窗定位改編自 [DogSC](https://github.com/laogou717/dogsc)，對應提交 `567fd6ed3bf113227dcf3e815f87ce60f0b69497`。DogSC 以 MIT 許可釋出，版權歸 2026 神煩老狗所有。

完整的 MIT 許可文字隨 AppPorts 一起散布，原始碼副本位於 [AppPorts/Resources/DogSC-LICENSE.txt](https://github.com/wzh4869/AppPorts/blob/main/AppPorts/Resources/DogSC-LICENSE.txt)。應用程式「關於」視窗中的「開放原始碼授權條款」連結指向本頁。

## 文件站 {#section-3}

| 專案 | 用途 | 許可證 |
| --- | --- | --- |
| [Fumadocs](https://github.com/fuma-nama/fumadocs) | 文件介面、MDX 與搜尋 | MIT |
| [Next.js](https://github.com/vercel/next.js) | 頁面路由與靜態匯出 | MIT |
| [React](https://github.com/facebook/react) | 介面元件 | MIT |
| [Tailwind CSS](https://github.com/tailwindlabs/tailwindcss) | 頁面樣式 | MIT |
| [Lucide](https://github.com/lucide-icons/lucide) | 文件站圖示 | ISC |
| [Mermaid](https://github.com/mermaid-js/mermaid) | 流程圖 | MIT |
| [ZBSearch](https://github.com/micheleriva/zbsearch) | 本地搜尋 | Apache-2.0 |

## 應用內圖示 {#section-4}

AppPorts 的應用內圖示使用 macOS 提供的 SF Symbols，遵循 Apple 的 SF Symbols 使用條款。
