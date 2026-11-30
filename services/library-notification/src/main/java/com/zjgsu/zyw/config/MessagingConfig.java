package com.zjgsu.zyw.config;

import org.springframework.amqp.core.*;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

@Configuration
public class MessagingConfig {

    public static final String EXCHANGE = "library.borrow.exchange";
    public static final String ROUTING_KEY = "borrow.created";
    public static final String QUEUE = "library.notification.borrow.queue";
    public static final String DLX = "library.dlx.exchange";
    public static final String DLX_KEY = "borrow.created.dlq";
    public static final String DLQ = "library.notification.borrow.dlq";

    @Bean
    DirectExchange borrowExchange() {
        return new DirectExchange(EXCHANGE, true, false);
    }

    @Bean
    Queue notificationQueue() {
        return QueueBuilder.durable(QUEUE)
                .deadLetterExchange(DLX)
                .deadLetterRoutingKey(DLX_KEY)
                .build();
    }

    @Bean
    Binding borrowBinding() {
        return BindingBuilder.bind(notificationQueue()).to(borrowExchange()).with(ROUTING_KEY);
    }

    @Bean
    DirectExchange deadLetterExchange() {
        return new DirectExchange(DLX, true, false);
    }

    @Bean
    Queue deadLetterQueue() {
        return QueueBuilder.durable(DLQ).build();
    }

    @Bean
    Binding deadLetterBinding() {
        return BindingBuilder.bind(deadLetterQueue()).to(deadLetterExchange()).with(DLX_KEY);
    }
}
