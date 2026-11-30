package com.zjgsu.zyw.listener;

import com.zjgsu.zyw.config.MessagingConfig;
import com.zjgsu.zyw.message.BorrowCreated;
import com.zjgsu.zyw.service.NotificationService;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.amqp.rabbit.annotation.RabbitListener;
import org.springframework.stereotype.Component;
import tools.jackson.databind.json.JsonMapper;

@Slf4j
@Component
@RequiredArgsConstructor
public class BorrowCreatedListener {

    private final NotificationService notifications;
    private final JsonMapper json;

    @RabbitListener(queues = MessagingConfig.QUEUE)
    public void receive(String payload) {
        BorrowCreated event = json.readValue(payload, BorrowCreated.class);

        if (event.getEventId() == null || event.getEventId().isBlank()
                || event.getReaderId() == null) {
            throw new IllegalArgumentException("eventId and readerId are required");
        }

        try {
            notifications.store(event);
            log.info("Processed event {}", event.getEventId());
        } catch (RuntimeException failure) {
            // 唯一索引冲突说明已处理过，其余异常继续抛给重试
            if (!notifications.exists(event.getEventId())) {
                throw failure;
            }
            log.info("Ignoring duplicate event {}", event.getEventId());
        }
    }
}