-- ============================================================
-- 通知库：library_notification（独立账号 notification_svc）
-- 容器首次启动时自动执行；本地重复执行也安全
-- 通知由 BorrowCreatedEvent 异步写入，不预置演示数据
-- ============================================================

CREATE DATABASE IF NOT EXISTS library_notification
    DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;

CREATE USER IF NOT EXISTS 'notification_svc'@'%' IDENTIFIED BY 'notification_pass';
ALTER USER 'notification_svc'@'%' IDENTIFIED BY 'notification_pass';
GRANT ALL PRIVILEGES ON library_notification.* TO 'notification_svc'@'%';
FLUSH PRIVILEGES;

USE library_notification;

CREATE TABLE IF NOT EXISTS notification (
    id               BIGINT       NOT NULL AUTO_INCREMENT COMMENT '主键',
    event_id         VARCHAR(64)  NOT NULL COMMENT '事件幂等键，唯一',
    type             VARCHAR(32)  NOT NULL COMMENT 'BorrowCreated/BorrowOverdue',
    reader_id        INT          NOT NULL COMMENT '读者 ID，逻辑关联 library_user.reader.id',
    book_id          INT          DEFAULT NULL COMMENT '图书 ID，逻辑关联 library_book.book.id',
    borrow_record_id INT          DEFAULT NULL COMMENT '借阅记录 ID，逻辑关联 library_borrow.borrow_record.id',
    title            VARCHAR(64)  NOT NULL COMMENT '标题',
    content          VARCHAR(255) NOT NULL COMMENT '正文',
    read_flag        TINYINT      NOT NULL DEFAULT 0 COMMENT '0 未读 / 1 已读',
    read_at          DATETIME     DEFAULT NULL COMMENT '阅读时间，未读为 NULL',
    created_at       DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
    PRIMARY KEY (id),
    UNIQUE KEY uk_event_id (event_id),
    KEY idx_reader_created (reader_id, created_at),
    KEY idx_reader_unread (reader_id, read_flag)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='站内通知表';
