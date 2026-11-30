package com.zjgsu.zyw.enity;

import lombok.AllArgsConstructor;
import lombok.Builder;
import lombok.Data;
import lombok.NoArgsConstructor;

import java.time.LocalDateTime;

/**
 * 站内通知实体，对应 library_notification.notification 表。
 */
@Data
@Builder
@NoArgsConstructor
@AllArgsConstructor
public class Notification {

    /** 主键 */
    private Long id;

    /** 事件幂等键，对应 notification.event_id 唯一索引 */
    private String eventId;

    /** 事件类型：BorrowCreated / BorrowOverdue */
    private String type;

    /** 接收读者，逻辑关联 library_user */
    private Integer readerId;

    /** 相关图书，逻辑关联 library_book */
    private Integer bookId;

    /** 借阅记录，逻辑关联 library_borrow */
    private Integer borrowRecordId;

    /** 标题 */
    private String title;

    /** 正文 */
    private String content;

    /** 0 未读 / 1 已读 */
    private Integer readFlag;

    /** 阅读时间，未读为 null */
    private LocalDateTime readAt;

    /** 创建时间 */
    private LocalDateTime createdAt;
}
