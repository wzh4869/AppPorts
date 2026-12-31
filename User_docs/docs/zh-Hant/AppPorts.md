# 簡介

AppPorts 是一款免費、開源的 macOS 應用程式與資料遷移工具。它幫助你把佔空間的應用程式、應用程式資料和自己的資料夾放到外接儲存裝置，並管理本機入口、接回與還原。你可以保留需要的內容，同時為 Mac 的內建儲存裝置騰出空間。

::: figure AppPorts 的「總覽」頁面：外接磁碟狀態、已遷移內容與待處理事項集中在一屏。
![AppPorts 總覽](image:interface-overview)
:::

應用程式和資料可以分開遷移。例如，你可以只搬走一個大型應用程式，也可以把應用程式留在本機，只遷移它支援遷移的資料目錄。不同內容有不同的限制，AppPorts 會依所選項目提供對應操作。

使用 AppPorts 前，請先閱讀[邊界與共識](/docs/consensus)，了解它能做什麼、不能做什麼，以及為什麼需要提前做好備份。

## 這份文件怎麼用 {#reading}

這份文件面向日常使用 AppPorts 的使用者，幫助你完成準備、遷移、還原，以及遇到問題後的處理。側欄分為七組：

| 你想做什麼 | 去哪裡 |
| --- | --- |
| 第一次使用，從安裝到第一次遷移 | 開始：[快速開始](/docs/faststart) |
| 認識每個頁面和按鈕，完成某一項操作 | 指南：[認識介面](/docs/interface)、[遷移應用](/docs/core)、[遷移資料](/docs/datamigrae/operation)、[還原、接回與解除連結](/docs/restore)、[外接磁碟與日常使用](/docs/storage-guide)、[設定與權限](/docs/settings) |
| 知道按鈕背後的原因與邊界 | 深入了解：[應用遷移方式](/docs/migration-strategy/portal)、[資料遷移方式](/docs/datamigrae/baseinfo)、[徽章與狀態](/docs/badges) |
| 閱讀實驗過程與方案取捨 | 部落格：[文章列表](/docs/blog/overview) |
| 遇到異常提示或陌生名詞 | 幫助與支援：[常見問題與排查](/docs/faq)、[目標碟存不住的應用程式資訊](/docs/storage-capabilities)、[名詞解釋](/docs/glossary) |
| 查看版本變化、贊助或參與貢獻 | 專案：[更新日誌](/docs/changelog)、[贊助](/docs/sponsor)、[貢獻者指南](/docs/contributing) |
| 查看已停用的舊方式 | 歷史功能歸檔：[歸檔索引](/docs/archive/overview) |

目前文件按最新介面和行為整理，包含尚未隨正式版發出的開發改動。已發布版本的變化見[更新日誌](/docs/changelog)；使用較早版本時，請留意文中的版本說明。

也可以參考 [DeepWiki 上的 AppPorts 文件](https://deepwiki.com/wzh4869/AppPorts)進一步了解專案。AppPorts 的來源，見[作者的部落格文章](https://www.shimoko.com/p/appports/)。

## AppPorts 的產品哲學 {#philosophy}

| 原則 | 對使用意味著什麼 |
| --- | --- |
| 透明體驗 | 盡量保留熟悉的開啟方式，讓應用程式搬到外接磁碟後仍能從本機入口啟動。 |
| 策略穩定 | 優先採用經過驗證的方式；遇到無法確認的資料、權限或目標衝突時，先說明問題。 |
| 低系統負擔 | 減少不必要的背景工作；磁碟維護與應用程式更新守護按事件和實際狀態執行，也可在設定中關閉。 |
| 廣泛國際化 | 讓更多語言的使用者能夠使用 AppPorts，並持續改善翻譯。 |
| 無障礙友善 | 為介面操作、狀態提示和輔助技術提供支援。 |

這些原則也意味著保留選擇：只遷移應用程式的使用者不必先研究容器資料；不符合掛載條件時，可以讓資料繼續留在本機。遷移後的內容仍依賴外接磁碟，重要資料也仍需要備份。

## 開始之前 {#before-start}

先了解要搬的是應用程式本體還是應用程式資料，再確認外接磁碟和權限。AppPorts 不會把不支援的目錄變成可遷移目錄，也不能保證任意應用程式在任意儲存裝置上都能照常運作。

::: figure 「應用程式遷移」頁面：左側「Mac 本機應用程式」，右側「外部儲存」；側欄按內容分為六個頁面入口。
![應用程式遷移頁](image:interface-apps)
:::

繼續閱讀：[邊界與共識](/docs/consensus) · [快速開始](/docs/faststart) · [外接磁碟與日常使用](/docs/storage-guide) · [隱私政策](/docs/privacy) · [開源許可](/docs/licenses)
