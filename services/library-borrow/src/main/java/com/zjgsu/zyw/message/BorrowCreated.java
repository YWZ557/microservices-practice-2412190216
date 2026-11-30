package com.zjgsu.zyw.message;

import lombok.AllArgsConstructor;
import lombok.Builder;
import lombok.Data;
import lombok.NoArgsConstructor;

import java.time.LocalDate;


@Data
@Builder
@NoArgsConstructor
@AllArgsConstructor
public class BorrowCreated {

    /**
     * 事件唯一标识，UUID。
     * 消费端用它做幂等键：{@code notification.event_id} 上有唯一索引，
     * 重复投递时插入冲突即判定为已处理。
     * 同时是日志关联键，生产、MQ、消费、通知表四处都用它串起来排查。
     */
    private String eventId;

    /**
     * 事件类型，固定为 {@code BorrowCreated}。
     * 取值与消息约定一致，便于消费端按类型分支，
     * 也为将来复用同一个 exchange 发布 {@code BorrowOverdue} 等事件留出空间。
     */
    private String type;

    /**
     * 事件发送时间，ISO-8601 字符串（如 {@code 2026-11-30T14:32:05.123Z}）。
     * 注意这是“发送时间”而非“借阅发生时间”，在事务提交后才赋值；
     * 仅用于排查和排序，不参与业务判断。
     */
    private String occurredAt;

    /**
     * 借阅记录主键，对应 {@code borrow_record.id}。
     * 消费端可用它把通知与具体借阅记录关联起来，便于跳转与对账。
     * 该值依赖 {@code BorrowMapper.xml} 中 {@code createRecord} 的
     * {@code useGeneratedKeys="true"} 回填，否则为 null。
     */
    private Integer borrowRecordId;

    /**
     * 读者 ID，对应 {@code reader.id}，逻辑关联 {@code library_user} 库。
     * 消费端据此确定通知的接收人，是必填字段。
     */
    private Integer readerId;

    /**
     * 读者姓名快照，事务提交后通过 {@code UserClient} 查询补全。
     * 存快照是为了让消费端不必回调读者服务，读者后续改名不影响历史通知；
     * 查询失败时为 null，不阻断消息发送。
     */
    private String readerName;

    /**
     * 图书 ID，对应 {@code book.id}，逻辑关联 {@code library_book} 库。
     */
    private Integer bookId;

    /**
     * 书名快照，事务提交后通过 {@code BookClient} 查询补全。
     * 通知正文需要展示中文书名，同样允许为 null。
     */
    private String bookName;

    /**
     * 借出日期，与 {@code BorrowRecord.borrowDate} 一致。
     * 序列化后为 {@code yyyy-MM-dd}，消费端同样用 {@link LocalDate} 接收。
     */
    private LocalDate borrowDate;

    /**
     * 应还日期，与 {@code BorrowRecord.dueDate} 一致。
     * 通知正文里的“应于 xxxx-xx-xx 前归还”取自该字段。
     */
    private LocalDate dueDate;

    /**
     * 借阅状态，固定为 {@code BORROWED}。
     * 取值来自 {@code BorrowStatusConstant.BORROWED}，不要另写字符串字面量，
     * 避免与数据库中的状态值不一致。
     */
    private String status;
}
