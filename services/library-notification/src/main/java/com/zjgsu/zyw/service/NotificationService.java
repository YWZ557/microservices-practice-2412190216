package com.zjgsu.zyw.service;

import com.zjgsu.zyw.enity.Notification;
import com.zjgsu.zyw.mapper.NotificationMapper;
import com.zjgsu.zyw.message.BorrowCreated;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.time.LocalDateTime;
import java.util.List;

@Slf4j
@Service
@RequiredArgsConstructor
public class NotificationService {

    private final NotificationMapper mapper;

    /**
     * 写入通知。event_id 唯一索引负责并发去重，
     * 冲突时抛出异常由 Listener 判定是否重复事件。
     */
    @Transactional
    public void store(BorrowCreated event) {
        mapper.insert(Notification.builder()
                .eventId(event.getEventId())
                .type(event.getType())
                .readerId(event.getReaderId())
                .bookId(event.getBookId())
                .borrowRecordId(event.getBorrowRecordId())
                .title("借阅成功")
                .content(String.format("《%s》已借出，应于 %s 前归还。",
                        event.getBookName(), event.getDueDate()))
                .readFlag(0)
                .createdAt(LocalDateTime.now())
                .build());
    }

    @Transactional(readOnly = true)
    public boolean exists(String eventId) {
        return mapper.countByEventId(eventId) > 0;
    }

    public List<Notification> listByReader(Integer readerId) {
        return mapper.listByReaderId(readerId);
    }
}
